# 远程入口

## SSH

I2 优先用板载 RJ-45。HP QuickSpecs 列板载 Intel I219-LM 和 Intel X722 1GbE，Linux 分别用 `e1000e` 和 `i40e`。HP 的双口 10GbE 模块是选配。有线插通后，在本机控制台记录实际接口、驱动和协商速率。 [HP Z8 G4 网络规格](https://h30434.www3.hp.com/psg/attachments/psg/Business-PC-Workstation-POS/44704/1/Z8%20G4%20Quickspecs%20v67.pdf#page=77) · [NetworkManager 连接属性](https://networkmanager.dev/docs/api/latest/nm-settings-nmcli.html)

```bash
sudo apt install ethtool
nmcli device status
nmcli connection show --active
nic='REPLACE_WITH_ETHERNET_INTERFACE'
profile='REPLACE_WITH_ETHERNET_PROFILE'
sudo ethtool -i "$nic"
sudo ethtool "$nic"
sudo ethtool -P "$nic"
sudo nmcli connection modify "$profile" connection.autoconnect yes connection.permissions '' \
    802-3-ethernet.cloned-mac-address permanent ipv4.route-metric 100 ipv6.route-metric 100
sudo nmcli connection up "$profile"
ip -br address show dev "$nic"
ip route show default
```

用 `ethtool -P` 打印的有线 MAC 在路由器做 DHCP 地址保留。千兆板载口接通时预期 `Speed: 1000Mb/s`、`Duplex: Full`，按实际读数记录。mini 与 Mac 也各自检查实际协商速率。

**没有网线时用 AX210 过渡。** 先加内核参数 `iommu=pt`，否则[关机可能卡住](../host/INSTALL.md#关机或重启卡住)。从 Xfce 面板连 Wi-Fi，再用下面的命令保存系统级连接；做 DHCP 保留时用 AX210 的实际永久 MAC。

```bash
nmcli connection show --active
profile='REPLACE_WITH_WIFI_PROFILE'
sudo nmcli connection modify "$profile" connection.autoconnect yes \
    connection.permissions '' 802-11-wireless.cloned-mac-address permanent \
    ipv4.route-metric 600 ipv6.route-metric 600
sudo nmcli connection up "$profile"
ip -br link
ip -br address
```

如果重启停在登录界面时 Wi-Fi 未连接，在本机打开 Xfce 的连接编辑器。家庭 WPA-PSK/SAE 网络在 `Wi-Fi Security` 中选择为所有用户保存密码，重新连接，再测试一次。这样密码由系统连接配置保存，开机时即可使用。有线连通并在登录界面确认 SSH 可用后，正常关机断电，拆下 AX210 和其蓝牙内部 USB 线，再用有线重验。若 DHCP 地址变了，把客户端 SSH 别名指向新的地址。

`i1-setup` 已装好 SSH 服务。在自己的电脑上放公钥，再开第二个终端确认不问密码就能登录：

```bash
ssh-copy-id jackywang@Z8的地址
ssh jackywang@Z8的地址
```

公钥登录成功后，在 Z8 上关闭密码登录。文件名以 `00-` 开头，排在同目录其他文件前面，先读到的值生效。保持当前连接，用新连接再验一次。 [sshd_config](https://manpages.ubuntu.com/manpages/resolute/man5/sshd_config.5.html)

```bash
echo 'PasswordAuthentication no' | sudo tee /etc/ssh/sshd_config.d/00-key-only.conf
sudo sshd -t && sudo systemctl restart ssh
```

重启后先停在登录界面，从自己的电脑验证网络与 SSH 能自行恢复。把 [SSH 样例](ssh_config.example)的 Host 块合并到客户端 `~/.ssh/config`，`HostName` 填保留 IP 或 Tailscale 名称。`ssh z8` 登录，`ssh -NT z8-ports` 转发推理端口。Linux 客户端访问编译农场用 `ssh -NT z8-build`，客户端的 18980、18983 分别转到 max 的 8980 和 8983。

## Tailscale

不在家里时经 Tailscale 连这台机器。在 Z8 上安装，按打印的网址登录；自己的电脑装客户端并登录同一账号。 [Linux 安装](https://tailscale.com/kb/1031/install-linux)

```bash
curl -fsSL https://tailscale.com/install.sh | sh
sudo tailscale up
tailscale ip -4
```

登录默认 180 天到期，到期后远程就断了。在管理页对这台机器选 `Disable key expiry`。SSH、RDP 和 Moonlight 都可以用 Tailscale 的地址。 [密钥到期](https://tailscale.com/kb/1028/key-expiry)

## xrdp

xrdp 给一个独立的远程 Xfce 桌面，本机停在登录界面时也能用。从 `z8-kit` 根运行：

```bash
bash host/run-step.sh i2-xrdp
```

它安装 xrdp，把 [`xsession.example`](xsession.example) 复制到 `~/.xsession`，并在 `/etc/xrdp/startwm.sh` 里清掉两个环境变量，避免远程桌面的 `DISPLAY` 传到本机桌面的用户总线。最后应打印 3389 的监听。

RDP 客户端的电脑名填 Z8 的局域网地址，不在家时填 `tailscale ip -4` 打印的地址，选择 Xorg，用 `jackywang` 和系统密码登录。

xrdp 在所有地址上监听，局域网里的机器可以直接连，所以挡在前面的只有系统密码，而这个账号有 `sudo` 权限。密码要够强，路由器不要把 3389 转发到外网。

远程桌面里会弹出 `System policy prevents Wi-Fi scans` 要密码，因为远程会话不算本机会话。点 Cancel 不影响 Wi-Fi；嫌烦就放行这一项：

```bash
sudo tee /etc/polkit-1/rules.d/50-z8-wifi-scan.rules <<'EOF'
polkit.addRule(function(action, subject) {
    if (action.id == "org.freedesktop.NetworkManager.wifi.scan" && subject.user == "jackywang")
        return polkit.Result.YES;
});
EOF
```

登录失败时看 `journalctl -u xrdp -u xrdp-sesman` 和 `~/.xsession-errors`。分别在本机 Xfce 已登录和未登录时测试一次。`bash host/run-step.sh i2-remote` 一次打印当前网络、SSH 配置校验、服务状态与本机的 22/3389 监听。

## Sunshine

Sunshine 把 P1000 上的**本机** Xfce 桌面串流给 Moonlight。先装好 [R580 驱动](../host/INSTALL.md#安装并锁定-nvidia-显卡驱动)并重启，在本机登录 Xfce，再从 `z8-kit` 根运行（SSH 和远程桌面里也可以）：

```bash
bash host/run-step.sh i3-sunshine
```

它下载 Sunshine `v2026.914.233613` 的官方 Ubuntu 26.04 包，核对 SHA-256 后安装，写入 [`sunshine.conf.example`](sunshine.conf.example)（只用 H.264），并让 Sunshine 只看到 P1000，因为 V100 也能编码，而 CUDA 默认把最快的卡排在第一。Xfce 不会激活该服务所等的 `graphical-session.target`，所以由 [自启动项](sunshine-autostart.desktop.example)在每次登录 Xfce 时启动它，xrdp 桌面除外。最后应打印 `active`。 [官方发布资产](https://github.com/SunshineStream/Sunshine/releases/expanded_assets/v2026.914.233613) · [CUDA 可见设备](https://docs.nvidia.com/cuda/archive/12.9.1/cuda-c-programming-guide/index.html#env-vars) · [NVIDIA NVENC 矩阵](https://developer.nvidia.com/video-encode-decode-support-matrix)

1. 浏览器打开步骤最后打印的 `https://…:47990`，接受自签名证书，设置用户名和密码。第一个打开的人就能设置，装好后马上做。
2. Moonlight 里添加 Z8 的地址，把它显示的 PIN 填进网页的 PIN 页。
3. Sunshine 只在本机已登录 Xfce 时可用；重启后停在登录界面时用 SSH 或 xrdp。
4. P1000 要接着显示器或虚拟屏。画面不对时，从 `xrandr` 和 Sunshine 日志找到实际接口，填写 `output_name`。 [Sunshine 显示与编码配置](https://docs.lizardbyte.dev/projects/sunshine/latest/md_docs_2configuration.html#output_name)

**待处理（2026-12-28）：** Moonlight 已能连接，但串流时 `nvidia-smi encodersessions` 五张卡都没有编码会话，目前按 CPU 编码使用。改用 P1000 时，先看下面日志里的 `Found H.264 encoder` 和 nvenc 报错。

核对编码会话和接口：

```bash
nvidia-smi --query-gpu=index,name,uuid,pci.bus_id --format=csv
xrandr --query
journalctl --user -b -u app-dev.lizardbyte.app.Sunshine.service --no-pager
# Moonlight 正在串流 1080p60 H.264 时核对 Sunshine 编码会话的 GPU。
nvidia-smi encodersessions
```

如果接坞后**画面**落到错误 GPU，先确认 F10 的主显卡是槽 6。P1000 的 PCI 地址以接坞后为准。需要显式固定时，为 LightDM 本机 `seat0` 指定 `/etc/X11/z8-console.conf`，在 `/etc/lightdm/lightdm.conf.d/90-z8-console.conf` 写 `[Seat:seat0]` 和 `xserver-config=z8-console.conf`。Xorg 配置用下面的 `Device` 与 `Screen`。示例 `0000:3b:00.0` 转成十进制 `PCI:59:0:0`，实际安装前替换。通过 SSH 保持一条连接，再重启显示管理器验证本地桌面。若启动失败，移走该 LightDM drop-in 后重启显示管理器即可回退。 [LightDM seat 配置](https://github.com/ubuntu/lightdm/blob/main/data/lightdm.conf) · [Xubuntu Xorg BusID](https://manpages.ubuntu.com/manpages/resolute/man5/xorg.conf.5.html)

```text
Section "Device"
    Identifier "P1000"
    Driver "nvidia"
    BusID "PCI:59:0:0"
EndSection
Section "Screen"
    Identifier "P1000Screen"
    Device "P1000"
EndSection
```
