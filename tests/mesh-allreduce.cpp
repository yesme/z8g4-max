// The mesh all-reduce of z8-kit/inference/maya-mesh-allreduce.patch, run without a GPU.
//
// The patch keeps what a GPU thread does in one header (ds4_mesh_ar.cuh), written against a platform type. Here the
// platform is the host: a thread for every GPU thread, a barrier for a block's meeting point, atomic words for the
// flags. The values themselves are plain memory, as on the GPUs, so a build with -fsanitize=thread also shows whether
// any value is read while it is written.
#include "ds4_mesh_ar.cuh"

#include <pthread.h>

#include <atomic>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <string>
#include <thread>
#include <vector>

using namespace maya::ds4;

namespace {

struct V4 {
    float x, y, z, w;
};

uint64_t now_ns() {
    return (uint64_t) std::chrono::duration_cast<std::chrono::nanoseconds>(
               std::chrono::steady_clock::now().time_since_epoch())
        .count();
}

struct Host {
    pthread_barrier_t* bar;
    void sync() { pthread_barrier_wait(bar); }
    void fence() { std::atomic_thread_fence(std::memory_order_seq_cst); }
    uint64_t now() { return now_ns(); }
    void pause() { std::this_thread::yield(); }
    unsigned flag_load(const unsigned* p) { return __atomic_load_n(p, __ATOMIC_SEQ_CST); }
    void flag_store(unsigned* p, unsigned v) { __atomic_store_n(p, v, __ATOMIC_SEQ_CST); }
    void fail(unsigned* error, unsigned code) {
        unsigned none = 0;
        __atomic_compare_exchange_n(error, &none, code, false, __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST);
    }
    bool failed(const unsigned* error) { return __atomic_load_n(error, __ATOMIC_SEQ_CST) != 0; }
    template <class V>
    V fresh(const V* p) { return *p; }
    float add(float a, float b) { return a + b; }
};

// the members of a group, each with its own pool, flags and error word, as init_mesh_ar lays them out
struct Group {
    int nm;
    std::vector<std::vector<float>> pool;
    std::vector<std::vector<unsigned>> flags;
    std::vector<unsigned> error;
    std::vector<MeshAr> ar;

    Group(int members, bool pull, size_t stride, int two_from, double timeout_s)
        : nm(members), pool((size_t) members), flags((size_t) members), error((size_t) members, 0u),
          ar((size_t) members) {
        for (int m = 0; m < nm; ++m) {
            pool[(size_t) m].assign(mesh_pool_floats(nm, stride, pull), -7.0f);
            flags[(size_t) m].assign(mesh_flag_words(nm), 0u);
        }
        for (int mi = 0; mi < nm; ++mi) {
            MeshAr& a = ar[(size_t) mi];
            for (int m = 0; m < nm; ++m) {
                a.pool[m] = pool[(size_t) m].data();
                a.flags[m] = flags[(size_t) m].data();
            }
            a.error = &error[(size_t) mi];
            a.stride = stride;
            a.timeout_ticks = (uint64_t) (timeout_s * 1e9);
            a.nm = nm;
            a.pull = pull ? 1 : 0;
            a.two_from = two_from;
        }
    }
    unsigned error_of(int mi) { return __atomic_load_n(&error[(size_t) mi], __ATOMIC_SEQ_CST); }
    bool flags_at_rest() {
        for (auto& words : flags)
            for (unsigned& word : words)
                if (__atomic_load_n(&word, __ATOMIC_SEQ_CST) != 0u) return false;
        return true;
    }
};

// one call on one member: what the kernel's launch does, a thread for each of its blocks' threads
void call(Group& g, int mi, V4* x, int n4, unsigned seq, int nt) {
    const int blocks = mesh_blocks(n4, nt);
    std::vector<pthread_barrier_t> bars((size_t) blocks);
    std::vector<int> oks((size_t) blocks, 0);
    for (auto& bar : bars) pthread_barrier_init(&bar, nullptr, (unsigned) nt);
    std::vector<std::thread> threads;
    for (int block = 0; block < blocks; ++block)
        for (int tid = 0; tid < nt; ++tid)
            threads.emplace_back([&g, &bars, &oks, mi, x, n4, seq, nt, blocks, block, tid] {
                Host host{&bars[(size_t) block]};
                mesh_thread(host, x, n4, g.ar[(size_t) mi], mi, seq, block, blocks, tid, nt, oks[(size_t) block]);
            });
    for (auto& thread : threads) thread.join();
    for (auto& bar : bars) pthread_barrier_destroy(&bar);
}

uint32_t mix(uint32_t a, uint32_t b, uint32_t c, uint32_t d) {
    uint32_t h = a * 2654435761u ^ (b + 0x9e3779b9u) * 2246822519u ^ (c + 0x85ebca6bu) * 3266489917u ^ d * 668265263u;
    h ^= h >> 15;
    h *= 2246822519u;
    h ^= h >> 13;
    return h;
}
// a member's partial of a call: values of very different sizes, so that their sum depends on the order of the additions
float part(uint32_t seed, int member, int round, int at) {
    const uint32_t h = mix(seed, (uint32_t) member, (uint32_t) round, (uint32_t) at);
    static const float scale[4] = {1e-3f, 1.0f, 1e3f, 1e6f};
    return (float) ((int) (h % 2001u) - 1000) * scale[h >> 20 & 3u];
}

struct Plan {
    int n4, nt;
};

int failures = 0;
void check(bool ok, const std::string& what) {
    if (!ok) {
        std::printf("FAILED: %s\n", what.c_str());
        ++failures;
    }
}

// every member makes the same calls, at its own pace; each must end every call with the sums in member order
void sums(int nm, bool pull, int two_from, const std::vector<Plan>& plan, unsigned first_seq, uint32_t seed) {
    int longest = 0;
    for (const Plan& p : plan) longest = p.n4 > longest ? p.n4 : longest;
    Group g(nm, pull, (size_t) longest * 4, two_from, 120.0);
    std::vector<int> wrong((size_t) nm, 0);
    std::vector<std::thread> members;
    for (int mi = 0; mi < nm; ++mi)
        members.emplace_back([&g, &plan, &wrong, mi, nm, seed, first_seq, longest] {
            std::vector<float> x((size_t) longest * 4), want((size_t) longest * 4);
            unsigned seq = first_seq;
            for (size_t round = 0; round < plan.size(); ++round) {
                const int n = plan[round].n4 * 4;
                for (int at = 0; at < n; ++at) {
                    x[(size_t) at] = part(seed, mi, (int) round, at);
                    float sum = part(seed, 0, (int) round, at);
                    for (int m = 1; m < nm; ++m) sum = sum + part(seed, m, (int) round, at);
                    want[(size_t) at] = sum;
                }
                // (a member late for some calls: the others have stored and wait, or have gone ahead)
                if (mix(seed, (uint32_t) mi, (uint32_t) round, 77u) % 3u == 0u)
                    std::this_thread::sleep_for(std::chrono::microseconds(mix(seed, (uint32_t) mi, (uint32_t) round, 78u) % 300u));
                call(g, mi, (V4*) x.data(), plan[round].n4, seq, plan[round].nt);
                if (std::memcmp(x.data(), want.data(), (size_t) n * sizeof(float)) != 0) ++wrong[(size_t) mi];
                seq = mesh_next(seq);
            }
        });
    for (auto& member : members) member.join();
    const std::string name = std::to_string(nm) + " members, " + (pull ? "pull" : "push") + ", two stages from " +
                             std::to_string(two_from) + " floats, first call " + std::to_string(first_seq);
    for (int mi = 0; mi < nm; ++mi) {
        check(wrong[(size_t) mi] == 0, name + ": member " + std::to_string(mi) + " ended " +
                                           std::to_string(wrong[(size_t) mi]) + " calls with other sums");
        check(g.error_of(mi) == 0u, name + ": member " + std::to_string(mi) + " has an error");
    }
    check(g.flags_at_rest(), name + ": a flag was left behind");
}

double seconds_since(uint64_t begin) { return (double) (now_ns() - begin) * 1e-9; }

// a member that never makes the call: the others wait until the timeout and say whom they waited for; their rows stay
// as they were, every later call of theirs ends at once, and the late member then waits in vain too
void never_comes(bool pull, int two_from) {
    const int nm = 3, n4 = 6, nt = 2;
    const double timeout_s = 0.4;
    Group g(nm, pull, (size_t) n4 * 4, two_from, timeout_s);
    std::vector<std::vector<float>> x((size_t) nm, std::vector<float>((size_t) n4 * 4));
    for (int mi = 0; mi < nm; ++mi)
        for (int at = 0; at < n4 * 4; ++at) x[(size_t) mi][(size_t) at] = part(5u, mi, 0, at);
    const auto before = x;
    const std::string name = std::string("a member that never comes (") + (pull ? "pull" : "push") + ", two stages from " +
                             std::to_string(two_from) + ")";
    uint64_t begin = now_ns();
    {
        std::thread a([&] { call(g, 0, (V4*) x[0].data(), n4, 1u, nt); });
        std::thread b([&] { call(g, 1, (V4*) x[1].data(), n4, 1u, nt); });
        a.join();
        b.join();
    }
    check(seconds_since(begin) >= timeout_s * 0.9, name + ": the wait ended before its time");
    for (int mi = 0; mi < 2; ++mi) {
        const unsigned e = g.error_of(mi);
        check(e != 0u && mesh_error_kind(e) == kMeshReady && mesh_error_member(e) == 2 && !mesh_error_other_call(e),
              name + ": member " + std::to_string(mi) + " does not say it waited for member 2's partial: " + std::to_string(e));
        check(x[(size_t) mi] == before[(size_t) mi], name + ": member " + std::to_string(mi) + "'s row changed");
    }
    begin = now_ns();
    call(g, 0, (V4*) x[0].data(), n4, 2u, nt);
    call(g, 1, (V4*) x[1].data(), n4, 2u, nt);
    check(seconds_since(begin) < timeout_s * 0.5, name + ": a call after the failure did not end at once");
    check(x[0] == before[0] && x[1] == before[1], name + ": a call after the failure changed a row");
    call(g, 2, (V4*) x[2].data(), n4, 2u, nt);
    const unsigned late = g.error_of(2);
    check(late != 0u && mesh_error_kind(late) == kMeshReady && !mesh_error_other_call(late),
          name + ": the late member did not fail: " + std::to_string(late));
    check(x[2] == before[2], name + ": the late member's row changed");
}

// members that count differently, with numbers of the same slot: each finds another call's flag and ends at once
void out_of_step(bool pull) {
    const int nm = 3, n4 = 4, nt = 2;
    Group g(nm, pull, (size_t) n4 * 4, 0, 30.0);
    std::vector<std::vector<float>> x((size_t) nm, std::vector<float>((size_t) n4 * 4, 1.0f));
    const auto before = x;
    const unsigned seq[3] = {3u, 3u, 1u};
    const uint64_t begin = now_ns();
    std::vector<std::thread> members;
    for (int mi = 0; mi < nm; ++mi)
        members.emplace_back([&g, &x, &seq, mi, n4, nt] { call(g, mi, (V4*) x[(size_t) mi].data(), n4, seq[mi], nt); });
    for (auto& member : members) member.join();
    const std::string name = std::string("members out of step (") + (pull ? "pull" : "push") + ")";
    check(seconds_since(begin) < 10.0, name + ": it took the timeout to notice");
    for (int mi = 0; mi < nm; ++mi) {
        const unsigned e = g.error_of(mi);
        check(e != 0u && mesh_error_other_call(e) && (mi == 2 ? mesh_error_member(e) < 2 : mesh_error_member(e) == 2),
              name + ": member " + std::to_string(mi) + " does not name a member out of step with it: " + std::to_string(e));
        check(x[(size_t) mi] == before[(size_t) mi], name + ": member " + std::to_string(mi) + "'s row changed");
    }
}

void layout() {
    check(mesh_next(0u) == 1u && mesh_next(1u) == 2u && mesh_next(0xfffffffeu) == 0xffffffffu &&
              mesh_next(0xffffffffu) == 2u,
          "the calls' numbers: 0 is never one, and the slot changes with every call");
    for (unsigned seq = 0xfffffff0u, n = 0; n < 40; ++n) {
        const unsigned next = mesh_next(seq);
        check(next != 0u && (next & 1u) != (seq & 1u), "the calls' numbers around the wrap");
        seq = next;
    }
    const unsigned e = mesh_error(kMeshSummed, 15, 63, true);
    check(mesh_error_kind(e) == kMeshSummed && mesh_error_member(e) == 15 && mesh_error_block(e) == 63 &&
              mesh_error_other_call(e) && e != 0u,
          "an error word gives back what it was made of");
    check(mesh_error(kMeshReady, 0, 0, false) != 0u, "an error word is never 0");
    check(mesh_blocks(1, 256) == 1 && mesh_blocks(1280, 256) == 5 && mesh_blocks(1 << 20, 256) == kMeshBlocks,
          "the blocks of a call");
    check(mesh_pool_floats(4, 100, false) == 2 * 5 * 100 && mesh_pool_floats(4, 100, true) == 2 * 2 * 100,
          "the pool's size");
}

}  // namespace

int main(int argc, char** argv) {
    const bool quick = argc > 1 && std::strcmp(argv[1], "quick") == 0;   // (a sanitizer's build: fewer threads)
    layout();
    // calls of changing sizes, so of changing numbers of blocks; with two stages from 16 floats, both shapes in turn
    const std::vector<Plan> small = {{1, 1}, {6, 2}, {2, 2}, {12, 3}, {5, 2}, {12, 2}, {1, 2}, {9, 3},
                                     {4, 1}, {12, 3}, {3, 3}, {7, 2}, {12, 1}, {2, 1}, {11, 2}, {6, 3}};
    const std::vector<Plan> wide = {{1, 1}, {6, 2}, {2, 2}, {4, 2}, {6, 1}, {3, 2}, {5, 2}, {6, 2}, {1, 2}, {6, 2}};
    uint32_t seed = 1;
    for (int nm : {2, 3, 4, 5, 8, 16}) {
        if (quick && nm > 5) continue;
        for (int pull = 0; pull < 2; ++pull)
            for (int two_from : {0, 16}) {
                if (nm == 2 && two_from != 0) continue;   // (a pair never takes two stages)
                sums(nm, pull != 0, two_from, nm > 5 ? wide : small, 1u, seed++);
            }
    }
    // the calls' numbers wrap: the slots still take turns
    sums(3, false, 16, small, 0xfffffff8u, seed++);
    sums(4, true, 16, small, 0xfffffff9u, seed++);
    for (int pull = 0; pull < 2; ++pull) {
        never_comes(pull != 0, 0);
        never_comes(pull != 0, 16);
        out_of_step(pull != 0);
    }
    if (failures != 0) {
        std::printf("mesh all-reduce: %d checks failed\n", failures);
        return 1;
    }
    std::printf("mesh all-reduce: the sums are the same on every member, in both shapes and both ways\n");
    return 0;
}
