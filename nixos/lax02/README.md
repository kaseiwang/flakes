# lax02

这台 KVM 使用 BIOS 引导，系统盘为 20 GiB 的 `/dev/vda`，扇区大小为 512 字节。
单张 VirtIO 网卡保留 `eth0` 名称。IPv4 使用 `179.253.254.26/32` 和链路上的网关
`193.41.250.250`，IPv6 地址和默认路由由 RA 配置。

盘尾的 `/dev/vda4` 是 1 GiB 的 swap 分区，分区标签为 `SWAP`。
NixOS 通过 `randomEncryption` 在每次启动时用新随机密钥创建 dm-crypt 映射，
并在映射上启用 swap。无需在 Live 系统中格式化此分区或提供 swap 密钥。
该 swap 无法用于休眠恢复。启动后可用 `swapon --show` 和 `lsblk` 检查。

## 重建镜像

在仓库根目录执行。构建只使用加密的 `secrets.yaml`，不需要 age 私钥。
安装阶段的 `setupSecrets` 会报告缺少 `/var/lib/sops.key`。确认 GRUB 安装成功且
日志显示 `installation finished!`。写盘后、首次启动前，在 Live 系统中单独安装主机密钥。

```bash
set -euo pipefail
umask 077
nix build -o result-lax02-builder .#nixosConfigurations.lax02.config.system.build.diskoImagesScript
builder="$PWD/result-lax02-builder"
mkdir -p private-artifacts/lax02
out=$(mktemp -d "$PWD/private-artifacts/lax02/build.XXXXXX")
cd "$out"
"$builder" --build-memory 4096
test "$(stat -c %s lax02.raw)" = 21474836480
zstd -T4 -4 lax02.raw
sha256sum lax02.raw lax02.raw.zst > SHA256SUMS
pwd
```

## 在 Live 系统中写盘

将压缩包和 `SHA256SUMS` 传到救援系统。在救援系统中核对目标盘，确认该盘所有分区均未挂载，
需要保留的数据已备份。下面的命令会覆盖整块 `/dev/vda`。镜像文件应存放在目标盘之外。

```bash
set -euo pipefail
grep '  lax02.raw.zst$' SHA256SUMS | sha256sum -c -
test "$(blockdev --getsize64 /dev/vda)" = 21474836480
zstd -dc lax02.raw.zst | dd of=/dev/vda bs=4M iflag=fullblock conv=fsync status=progress
blockdev --rereadpt /dev/vda
udevadm settle
lsblk -o NAME,SIZE,FSTYPE,PARTLABEL /dev/vda
```

## 首次启动前安装密钥

确认 `/dev/vda3` 是分区标签为 `NIXOS_ROOT` 的 Btrfs 分区。核对 Live 系统的 SSH
主机指纹后，将本地 `private-artifacts/lax02/sops.key` 安全传到 Live 系统的
`/run/lax02-sops.key`，权限设为 `0600`。只传 lax02 的专用密钥，勿传管理员密钥。

在 Live 系统中以 root 执行。这里直接挂载 `persist` 子卷，启动时 impermanence
会把其中的 `var/lib` 绑定到 `/var/lib`，SOPS 由此读取 `/var/lib/sops.key`。

```bash
set -euo pipefail
test -s /run/lax02-sops.key
mnt=$(mktemp -d)
mount -t btrfs -o subvol=persist /dev/vda3 "$mnt"
install -D -o root -g root -m 0600 /run/lax02-sops.key "$mnt/var/lib/sops.key"
cmp /run/lax02-sops.key "$mnt/var/lib/sops.key"
sync
umount "$mnt"
rmdir "$mnt"
rm /run/lax02-sops.key
```

首次启动会生成新的 SSH 主机密钥。通过提供商控制台核对指纹后，使用
`modules/config/baseline.nix` 中已有的 SSH 授权密钥登录。

## 服务

三个 Shadowsocks 端口沿用 cone3 的密码。`3568` 和 `8690` 走系统默认路由，
`3569` 通过 `wgcf` 走 WARP。WARP 的 IPv4 和 IPv6 默认路由只供绑定到
`wgcf` 的连接使用。`cloudflared` 暂时关闭。

同一 WARP 密钥只允许一个客户端在线。迁移或回滚时，先关闭当前客户端并确认
`wgcf` 已消失，再在另一台机器上启用。回滚 cone3 到含 WARP 的旧版本前也要先停用 lax02 的 WARP。

WireGuard 接口 `wg0` 监听 UDP 2480，本机隧道地址为 `10.10.0.22/32` 和
`fdcd:ad38:cdc5:3:10:10:0:22/128`。对端使用 lax02 的独立公钥主动发起连接。
可在 lax02 执行 `wg show wg0 public-key` 查看公钥。
