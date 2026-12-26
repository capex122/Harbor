"""Usage: package.py <in.ipa> <out.ipa>. Makes a build ready for Sideloadly and AltStore.

The FFmpeg frameworks run from iOS 16 on, but their Info.plist asks for iOS 26. Their binaries are also read-only and
carry the signature of whoever built them, while a sideloading tool has to write its own.
"""
import plistlib, stat, struct, sys, zipfile

APP = "Payload/Harbor.app/"


def binary_minimum(data):
    """The highest iOS version any slice of a Mach-O file asks for."""
    offsets = [0]
    if data[:4] == b"\xca\xfe\xba\xbe":
        offsets = [struct.unpack_from(">I", data, 16 + 20 * i)[0] for i in range(struct.unpack_from(">I", data, 4)[0])]
    found = []
    for base in offsets:
        at = base + 32
        for _ in range(struct.unpack_from("<I", data, base + 16)[0]):
            command, size = struct.unpack_from("<II", data, at)
            if command == 0x32:  # LC_BUILD_VERSION
                v = struct.unpack_from("<I", data, at + 12)[0]
                found.append((v >> 16, v >> 8 & 255))
            at += size
    return max(found)


source = zipfile.ZipFile(sys.argv[1])
app = plistlib.loads(source.read(APP + "Info.plist"))
wanted = app["MinimumOSVersion"]
wanted_version = tuple(map(int, wanted.split(".")))
fixed = 0
with zipfile.ZipFile(sys.argv[2], "w", zipfile.ZIP_DEFLATED, compresslevel=9) as out:
    for item in source.infolist():
        name = item.filename
        if "/_CodeSignature/" in name:
            continue
        data = source.read(item)
        parts = name[len(APP):].split("/")
        if parts[0] == "Frameworks" and len(parts) == 3 and parts[2] == "Info.plist":
            info = plistlib.loads(data)
            binary = source.read(f"{APP}Frameworks/{parts[1]}/{info['CFBundleExecutable']}")
            if binary_minimum(binary) > wanted_version:
                sys.exit(f"{parts[1]} needs a newer iOS than the app")
            info["MinimumOSVersion"] = wanted
            data = plistlib.dumps(info)
            fixed += 1
        entry = zipfile.ZipInfo(name, item.date_time)
        entry.create_system = 3
        entry.compress_type = zipfile.ZIP_STORED if item.is_dir() else zipfile.ZIP_DEFLATED
        mode = item.external_attr >> 16 or (stat.S_IFDIR | 0o755 if item.is_dir() else stat.S_IFREG | 0o644)
        entry.external_attr = (mode | stat.S_IWUSR) << 16 | (item.external_attr & 0xFFFF)
        out.writestr(entry, data)

check = zipfile.ZipFile(sys.argv[2])
assert check.testzip() is None
names = {i.filename: i.external_attr >> 16 for i in check.infolist()}
assert names[APP + app["CFBundleExecutable"]] & 0o111, "the app is not executable"
assert any(n.startswith(APP + app.get("UILaunchStoryboardName", "?") + ".storyboardc/") for n in names), "without a launch screen iOS shrinks the app"
assert all(m & 0o200 for m in names.values()), "a file is still read-only"
assert fixed == sum(n.endswith(".framework/Info.plist") for n in names)
print(f"{sys.argv[2]}: iOS {wanted} and later, {fixed} frameworks")
