#!/system/bin/sh
# Only apply to the two verified files on this exact m2392 kernel and ROM.
set -eu
dir=$(cd "$(dirname "$0")" && pwd -P)
[ ! -e "$dir/disable" ] && [ ! -e "$dir/remove" ] || exit 0
[ "$(/system/bin/getprop ro.product.device)" = meizu20Inf ] || exit 0
[ "$(/system/bin/getprop ro.boot.slot_suffix)" = _a ] || exit 0
/system/bin/grep -Fxq 'ro.mi.os.version.incremental=OS4.0.8.0.XPCCNXM' /product/etc/build.prop || exit 0
sha() {
    result=$(/system/bin/sha256sum "$1") || return 1
    echo "${result%% *}"
}
[ "$(sha /sys/kernel/notes)" = c49ad534154c598d402e49399d2a0a244962fb78dce3389fa15f3baaa3c67e5b ] || exit 0
b=/system/etc/bpf/cputimeinstate/timeInState.bpf
a=/product/overlay/Meizu20InfDisplayFrameworkOverlay.apk
srcb=$dir/files/timeInState.bpf
srca=$dir/files/Meizu20InfDisplayFrameworkOverlay.apk
b0=eb0ab840dfab5b7ca1ade55a406a3b9c6ee04b090c546885003e0db01559499c
a0=dce8964794b4f9349d4c4a762e33db72ce48a712f5adf08e2178fc960ffe7c07
b1=e8e388d58cbb772fc3ea812ce9e76ac68b8311ee1f74fc6898545e87db272f1e
a1=8d48feb23ba3d76dccc5858c3e4aeea315051828790f173962a2a5b362558e06
for file in "$a" "$b" "$srca" "$srcb"; do
    [ -f "$file" ] && [ ! -L "$file" ] || exit 0
done
oldb=$(sha "$b")
olda=$(sha "$a")
case "$oldb:$olda" in
    "$b1:$a1") exit 0 ;;
    "$b0:$a0"|"$b1:$a0"|"$b0:$a1") ;;
    *) exit 0 ;;
esac
[ "$(sha "$srcb")" = "$b1" ] && [ "$(sha "$srca")" = "$a1" ] || exit 1
/system/bin/chcon u:object_r:system_file:s0 "$srcb" "$srca"
if [ "$oldb" = "$b0" ]; then
    /system/bin/mount -o bind "$srcb" "$b" || exit 1
fi
if [ "$olda" = "$a0" ]; then
    if ! /system/bin/mount -o bind "$srca" "$a"; then
        if [ "$oldb" = "$b0" ]; then /system/bin/umount "$b"; fi
        exit 1
    fi
fi
