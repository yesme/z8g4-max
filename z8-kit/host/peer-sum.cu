// The traffic of a symmetric all-reduce over direct links between the cards (NVLink), on every pair of cards at the
// same time, in one of two ways. Each result is checked word for word.
//   pull: every card sums its own rows with the rows it reads straight out of every other card's memory.
//   push: every card stores its rows into an inbox in every other card's memory, then sums what it was sent.
// A remote read waits for its answer and a remote store does not, so the two can differ a lot in speed.
#include <cuda_runtime.h>
#include <unistd.h>

#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>

namespace {

FILE* progress = nullptr;

// A line to the terminal and to the progress file, on the disk before the next test starts: after a freeze the file
// says how far the run came.
void say(const std::string& line) {
    std::printf("%s\n", line.c_str());
    std::fflush(stdout);
    if (progress != nullptr) {
        std::fprintf(progress, "%s\n", line.c_str());
        std::fflush(progress);
        fsync(fileno(progress));
    }
}

void require_cuda(cudaError_t status, const char* what) {
    if (status != cudaSuccess) {
        say(std::string(what) + ": " + cudaGetErrorString(status));
        std::exit(1);
    }
}

__global__ void fill_rows(uint32_t* rows, size_t words, uint32_t member) {
    const size_t stride = (size_t) gridDim.x * blockDim.x;
    for (size_t at = (size_t) blockIdx.x * blockDim.x + threadIdx.x; at < words; at += stride)
        rows[at] = (uint32_t) at * 2654435761u + member * 40503u + 1u;
}

// targets[m] is this card's slot in card m's inbox, and null for the card itself.
__global__ void push_rows(const uint32_t* rows, uint32_t* const* targets, int members, size_t words) {
    const size_t stride = (size_t) gridDim.x * blockDim.x;
    for (size_t at = (size_t) blockIdx.x * blockDim.x + threadIdx.x; at < words; at += stride) {
        const uint32_t value = rows[at];
        for (int m = 0; m < members; ++m)
            if (targets[m] != nullptr) targets[m][at] = value;
    }
}

// sources[m] points at card m's rows: in pull mode into card m's memory, through peer access; in push mode into this
// card's own inbox.
__global__ void sum_rows(uint32_t* sums, const uint32_t* const* sources, int members, size_t words) {
    const size_t stride = (size_t) gridDim.x * blockDim.x;
    for (size_t at = (size_t) blockIdx.x * blockDim.x + threadIdx.x; at < words; at += stride) {
        uint32_t total = 0;
        for (int m = 0; m < members; ++m) total += sources[m][at];
        sums[at] = total;
    }
}

__global__ void count_wrong(const uint32_t* sums, size_t words, uint32_t members, unsigned* wrong) {
    const size_t stride = (size_t) gridDim.x * blockDim.x;
    const uint32_t shift = 40503u * (members * (members - 1u) / 2u);
    unsigned mine = 0;
    for (size_t at = (size_t) blockIdx.x * blockDim.x + threadIdx.x; at < words; at += stride)
        if (sums[at] != members * ((uint32_t) at * 2654435761u + 1u) + shift) ++mine;
    if (mine != 0) atomicAdd(wrong, mine);
}

unsigned long number(const char* text, unsigned long low, unsigned long high, const char* name) {
    char* end = nullptr;
    const unsigned long value = std::strtoul(text, &end, 10);
    if (*text == '\0' || *end != '\0' || value < low || value > high) {
        std::fprintf(stderr, "%s must be %lu..%lu\n", name, low, high);
        std::exit(2);
    }
    return value;
}

}  // namespace

int main(int argc, char** argv) {
    if (argc < 7) {
        std::fprintf(stderr, "Usage: peer-sum PROGRESS_FILE REPETITIONS FILL_GIB HOST_COPIES pull|push MIB...\n"
                             "  FILL_GIB     memory to occupy on every card first, 0..64\n"
                             "  HOST_COPIES  1: copy from pinned host memory to every card during the sums; 0: not\n"
                             "  pull|push    read the other cards' rows, or store rows into the other cards\n"
                             "  MIB          rows a card, one test a size, 1..4096\n");
        return 2;
    }
    progress = std::fopen(argv[1], "a");
    if (progress == nullptr) {
        std::perror(argv[1]);
        return 2;
    }
    const unsigned long repeats = number(argv[2], 1, 100000, "REPETITIONS");
    const unsigned long fill_gib = number(argv[3], 0, 64, "FILL_GIB");
    const bool host_copies = number(argv[4], 0, 1, "HOST_COPIES") == 1;
    const std::string mode = argv[5];
    if (mode != "pull" && mode != "push") {
        std::fprintf(stderr, "The mode must be pull or push\n");
        return 2;
    }
    const bool push = mode == "push";
    std::vector<size_t> sizes;
    for (int i = 6; i < argc; ++i) sizes.push_back(number(argv[i], 1, 4096, "MIB") << 20);

    int count = 0;
    require_cuda(cudaGetDeviceCount(&count), "counting the cards");
    if (count < 2 || count > 16) {
        std::fprintf(stderr, "Expose 2 to 16 cards with CUDA_VISIBLE_DEVICES, found %d\n", count);
        return 2;
    }
    const size_t copy_bytes = 256u << 20;
    std::vector<void*> ballast(count, nullptr), host(count, nullptr), landing(count, nullptr);
    std::vector<cudaStream_t> work(count), copies(count);
    for (int card = 0; card < count; ++card) {
        require_cuda(cudaSetDevice(card), "selecting a card");
        for (int other = 0; other < count; ++other) {
            if (other == card) continue;
            int reachable = 0;
            require_cuda(cudaDeviceCanAccessPeer(&reachable, card, other), "asking for peer access");
            if (reachable == 0) {
                say("card " + std::to_string(card) + " cannot reach card " + std::to_string(other) + "'s memory");
                return 1;
            }
            require_cuda(cudaDeviceEnablePeerAccess(other, 0), "enabling peer access");
        }
        require_cuda(cudaStreamCreate(&work[card]), "creating a stream");
        require_cuda(cudaStreamCreate(&copies[card]), "creating a stream");
        if (fill_gib != 0) {
            require_cuda(cudaMalloc(&ballast[card], fill_gib << 30), "occupying card memory");
            require_cuda(cudaMemset(ballast[card], 1, fill_gib << 30), "touching the occupied memory");
        }
        if (host_copies) {
            require_cuda(cudaMallocHost(&host[card], copy_bytes), "pinning host memory");
            require_cuda(cudaMalloc(&landing[card], copy_bytes), "allocating the copies' target");
        }
    }
    say(mode + ": cards " + std::to_string(count) + ", every pair with peer access, " + std::to_string(fill_gib) +
        " GiB occupied a card, host copies " + (host_copies ? "on" : "off"));

    for (const size_t bytes : sizes) {
        const size_t words = bytes / sizeof(uint32_t);
        // inbox[card]: a slot for the rows of every card, in this card's memory (push only).
        std::vector<uint32_t*> rows(count), sums(count), inbox(count, nullptr);
        std::vector<const uint32_t**> sources(count);
        std::vector<uint32_t**> targets(count, nullptr);
        std::vector<unsigned*> wrong(count);
        say("starting " + std::to_string(bytes >> 20) + " MiB a card");
        for (int card = 0; card < count; ++card) {
            require_cuda(cudaSetDevice(card), "selecting a card");
            require_cuda(cudaMalloc(&rows[card], bytes), "allocating rows");
            require_cuda(cudaMalloc(&sums[card], bytes), "allocating sums");
            require_cuda(cudaMalloc(&sources[card], count * sizeof(uint32_t*)), "allocating the pointer table");
            require_cuda(cudaMalloc(&wrong[card], sizeof(unsigned)), "allocating the counter");
            if (push) {
                require_cuda(cudaMalloc(&inbox[card], bytes * count), "allocating the inbox");
                require_cuda(cudaMalloc(&targets[card], count * sizeof(uint32_t*)), "allocating the target table");
            }
            fill_rows<<<1024, 256, 0, work[card]>>>(rows[card], words, (uint32_t) card);
        }
        for (int card = 0; card < count; ++card) {
            // What this card reads for its sum, and in push mode where it stores its rows.
            std::vector<const uint32_t*> from(count);
            std::vector<uint32_t*> to(count, nullptr);
            for (int other = 0; other < count; ++other) {
                from[other] = !push || other == card ? rows[other] : inbox[card] + (size_t) other * words;
                if (push && other != card) to[other] = inbox[other] + (size_t) card * words;
            }
            require_cuda(cudaSetDevice(card), "selecting a card");
            require_cuda(cudaMemcpy(sources[card], from.data(), count * sizeof(uint32_t*), cudaMemcpyHostToDevice),
                         "writing the pointer table");
            if (push)
                require_cuda(cudaMemcpy(targets[card], to.data(), count * sizeof(uint32_t*), cudaMemcpyHostToDevice),
                             "writing the target table");
            require_cuda(cudaStreamSynchronize(work[card]), "filling the rows");
        }
        const auto began = std::chrono::steady_clock::now();
        for (unsigned long round = 0; round < repeats; ++round) {
            for (int card = 0; card < count; ++card) {
                require_cuda(cudaSetDevice(card), "selecting a card");
                if (host_copies)
                    require_cuda(cudaMemcpyAsync(landing[card], host[card], copy_bytes, cudaMemcpyHostToDevice,
                                                 copies[card]), "starting a host copy");
                if (push) push_rows<<<1024, 256, 0, work[card]>>>(rows[card], targets[card], count, words);
                else sum_rows<<<1024, 256, 0, work[card]>>>(sums[card], sources[card], count, words);
            }
            if (push) {
                // Every card's stores have arrived before any card sums what it was sent.
                for (int card = 0; card < count; ++card) {
                    require_cuda(cudaSetDevice(card), "selecting a card");
                    require_cuda(cudaStreamSynchronize(work[card]), "storing the rows");
                }
                for (int card = 0; card < count; ++card) {
                    require_cuda(cudaSetDevice(card), "selecting a card");
                    sum_rows<<<1024, 256, 0, work[card]>>>(sums[card], sources[card], count, words);
                }
            }
            for (int card = 0; card < count; ++card) {
                require_cuda(cudaSetDevice(card), "selecting a card");
                require_cuda(cudaStreamSynchronize(work[card]), "summing the rows");
                require_cuda(cudaStreamSynchronize(copies[card]), "copying from the host");
            }
        }
        const double seconds = std::chrono::duration<double>(std::chrono::steady_clock::now() - began).count();
        unsigned long all_wrong = 0;
        for (int card = 0; card < count; ++card) {
            unsigned found = 0;
            require_cuda(cudaSetDevice(card), "selecting a card");
            require_cuda(cudaMemset(wrong[card], 0, sizeof(unsigned)), "clearing the counter");
            count_wrong<<<1024, 256, 0, work[card]>>>(sums[card], words, (uint32_t) count, wrong[card]);
            require_cuda(cudaStreamSynchronize(work[card]), "checking the sums");
            require_cuda(cudaMemcpy(&found, wrong[card], sizeof(unsigned), cudaMemcpyDeviceToHost), "reading the counter");
            all_wrong += found;
            require_cuda(cudaFree(rows[card]), "freeing rows");
            require_cuda(cudaFree(sums[card]), "freeing sums");
            require_cuda(cudaFree(sources[card]), "freeing the pointer table");
            require_cuda(cudaFree(wrong[card]), "freeing the counter");
            if (push) {
                require_cuda(cudaFree(inbox[card]), "freeing the inbox");
                require_cuda(cudaFree(targets[card]), "freeing the target table");
            }
        }
        // What a card read from the other cards or stored into them, and how long a sum of rows this size took.
        const double remote_gb = (double) bytes * (count - 1) * repeats / 1e9;
        char line[256];
        std::snprintf(line, sizeof line,
                      "%s %4zu MiB a card: %lu sums in %.2f s, %.1f ms a sum, %.1f GB/s %s by each card, %lu wrong words",
                      mode.c_str(), bytes >> 20, repeats, seconds, 1000.0 * seconds / repeats, remote_gb / seconds,
                      push ? "stored into the others" : "read from the others", all_wrong);
        say(line);
        if (all_wrong != 0) return 1;
    }
    say(mode + ": all sums correct");
    return 0;
}
