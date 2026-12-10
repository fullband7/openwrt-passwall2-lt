# PassWall2 LT

This is a modified version of Passwall2 with changes including lightweight and faster code execution.
The main goal of this version is to make it suitable and performant for routers with Limited Flash Storage. the modifications include a noticeable reduction in the unnecessary dependencies as well as optimizations in the Lua codes.

## What's different

**Automatic subscription updates.** On the Node Subscribe page you can set an interval in hours (1 to 720) and subscriptions update on their own. If a download fails or the data is invalid, your existing nodes are kept. A dead subscription link won't wipe your node list anymore.

**GeoData handling.** Rule Manage has a small GeoData section. You can download GeoIP/GeoSite files there, `.dat` files for Xray, `.srs` files for Sing-Box

Extra external DAT files can be used in shunt rules with `geofile:`, for example `geofile:geoiran` or `geofile:geoiran:ir` reads from `/usr/share/v2ray/geoiran.dat`. You can use several of them in one rule. For Sing-Box, ready-made rule-sets work directly in rules too: `rule-set:local:/usr/share/sing-box/geosite.srs` or a remote `https://` link ending in `.srs`. The `geoview` tool is only needed if you want the classic `geoip:` / `geosite:` categories converted for Sing-Box.

**Interface.** The node tables and the Node Subscribe page were redesigned, and there's a built-in modal overlay.

**Removed.** The server side is gone completely, front-end and back-end. Same for the built-in self-update check — updates come from the releases here. The Clash subconverter, link sharing and per-subscription pages were also removed, and the old automatic geo-database pipeline of the original is replaced by the smaller GeoData section above.

## Performance

Most of this is about not doing the same work over and over, which you feel on slower routers and setups with a lot of nodes.

The full node list used to be recalculated several times during a single page load, once for every protocol type. Now it's computed once and reused. Common checks like file existence or whether a package is installed used to spawn a shell process each time; now they're direct in-process calls. Config generation also spawned two extra subprocesses for every custom DNS entry — that's now a single in-memory text operation. Long chains of repeated comparisons for protocol labels became one lookup table, and binary version lookups are cached within a request instead of shelling out every time.

The core API module (`api.lua`) ended up about 30% smaller too, 1,431 lines down to roughly 996, after the dead code paths were taken out.

## Security

A few real holes were fixed along the way:

- Command injection in dozens of places across the firewall, subscription and config generation scripts. The worst one let a value from an untrusted source — a node's "remarks" field — break out and run arbitrary shell commands as root when firewall rules were generated. Values are now escaped at the source.
- A path traversal in the log-viewing endpoints that could read files outside the log directory.
- A stored XSS where log content was shown in the admin browser without escaping.
- A helper that turned stored text into a Lua value by executing it. It now runs in a sandbox with no filesystem, network or shell access.
- Filesystem checks that shelled out to the OS were replaced with direct system calls, which can't be injected into.



## ⬇️ Installation

### OpenWrt 25.12

The APK packages are signed. Install the public key once so `apk` can verify the package without `--allow-untrusted`:

```sh
cat > /etc/apk/keys/passwall2-lt.pem <<'EOF'
-----BEGIN PUBLIC KEY-----
MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEwInn/UwVHBKHawoKWz9RcJI1OzYw
0j+xUAVnEBPSORnVCVV8BI2ILroXFAWthwYlWuLaQjE16DSRiWUYl2KLEw==
-----END PUBLIC KEY-----
EOF
```

Then install the package:

```sh
wget -O /tmp/luci-app-passwall2-lt-26.12-r10.apk https://github.com/fullband7/openwrt-passwall2-lt/releases/download/26.12-R10/luci-app-passwall2-lt-26.12-r10.apk
apk add /tmp/luci-app-passwall2-lt-26.12-r10.apk
rm /tmp/luci-app-passwall2-lt-26.12-r10.apk
service rpcd restart
```

### OpenWrt 24.10

```sh
wget -O /tmp/luci-app-passwall2-lt_26.12-r10_all.ipk https://github.com/fullband7/openwrt-passwall2-lt/releases/download/26.12-R10/luci-app-passwall2-lt_26.12-r10_all.ipk
opkg install /tmp/luci-app-passwall2-lt_26.12-r10_all.ipk
rm /tmp/luci-app-passwall2-lt_26.12-r10_all.ipk
service rpcd restart
```

After installing or updating, refresh LuCI with **Ctrl + F5**.

## License

GPL-3.0, same as the original PassWall2.
