"""Drives CellScope Link on an emulator: starts it as a user would, then acts as the paired iPhone."""
import hashlib, os, re, socket, struct, subprocess, sys, time
from cryptography.exceptions import InvalidTag
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

CODE, WRONG, PHONE, PKG = "ABCDEFGH2345", "WRONGWRONG22", "5551234567", "com.cellscope.link"

def adb(*a):
    return subprocess.run(["adb", *a], capture_output=True, text=True, errors="replace", timeout=60).stdout

def key(code):
    return hashlib.pbkdf2_hmac("sha256", code.encode(), b"CellScope link v1", 200_000)

def recv(s, n):
    data = b""
    while len(data) < n:
        part = s.recv(n - len(data))
        if not part: raise ConnectionError("closed")
        data += part
    return data

def ask(port, k, command):
    adb("forward", "tcp:7777", f"tcp:{port}")
    with socket.create_connection(("127.0.0.1", 7777), 15) as s:
        s.settimeout(25)
        hello, nonce = recv(s, 16), os.urandom(12)
        box = nonce + AESGCM(k).encrypt(nonce, command.encode(), b"ask" + hello)
        s.sendall(struct.pack(">I", len(box)) + box)
        reply = recv(s, struct.unpack(">I", recv(s, 4))[0])
        return AESGCM(k).decrypt(reply[:12], reply[12:], b"answer" + hello + nonce).decode()

def tap(label):
    for _ in range(15):
        adb("shell", "uiautomator", "dump", "/sdcard/ui.xml")
        m = re.search(r'text="%s"[^>]*bounds="\[(\d+),(\d+)\]\[(\d+),(\d+)\]"' % re.escape(label), adb("shell", "cat", "/sdcard/ui.xml"), re.I)
        if m:
            a, b, c, d = map(int, m.groups())
            adb("shell", "input", "tap", str((a + c) // 2), str((b + d) // 2))
            return
        time.sleep(2)
    sys.exit(f"no button {label}")

def notice(words, tries=20):
    for _ in range(tries):
        if words in adb("shell", "dumpsys", "notification", "--noredact"): return
        time.sleep(2)
    sys.exit(f"notification never said: {words}")

def find(tries=10):
    """The port is random, so try each one that is listening. Returns it with a first report."""
    for _ in range(tries):
        listening = "\n".join(l for l in adb("shell", "ss", "-ltn").splitlines() if "LISTEN" in l)
        for port in set(re.findall(r":(\d+)\s", listening)) - {"5555"}:
            try: return port, ask(port, key(CODE), "report")
            except Exception: pass
        time.sleep(3)
    sys.exit("no encrypted answer")

def value(report, name):
    m = re.search(rf"^{name}: (.*)$", report, re.M)
    if not m: sys.exit(f"missing {name}")
    return m.group(1)

def private(text, what):
    """No IMEI, SIM number or phone number may appear in what the app sends."""
    m = re.search(r"\d{14,}|\+\d{10,15}", text)
    if m: sys.exit(f"{what} contains a number that should have been removed")

for p in ["ACCESS_FINE_LOCATION", "ACCESS_COARSE_LOCATION", "ACCESS_BACKGROUND_LOCATION", "READ_PHONE_STATE", "POST_NOTIFICATIONS", "BLUETOOTH_ADVERTISE", "BLUETOOTH_CONNECT", "SEND_SMS", "RECEIVE_SMS"]:
    adb("shell", "pm", "grant", PKG, "android.permission." + p)
prefs = f"<map><string name=\"code\">{CODE}</string><string name=\"number\">{PHONE}</string></map>"
subprocess.run(["adb", "shell", f"run-as {PKG} sh -c 'mkdir -p shared_prefs; cat > shared_prefs/link.xml'"], input=prefs, text=True)
adb("emu", "geo", "fix", "-99.9", "41.5")
adb("shell", "am", "start", "-W", "-n", f"{PKG}/.MainActivity")
tap("Start sharing")
notice("Location is shared with your iPhone")

port, report = find()
# The emulator passes on a position only while something is listening, so set it and ask again, as the iPhone does.
for _ in range(12):
    adb("emu", "geo", "fix", "-99.9", "41.5")
    report = ask(port, key(CODE), "report")
    if "\nlat: " in report: break
    time.sleep(2)
print(report)
assert report.startswith("CellScope " + CODE)
for k in ["lat: 41.5", "lon: -99.9", "battery: ", "model: ", "radio: ", "cell: ", "boots: ", "boot: ", "sim: ready"]:
    assert "\n" + k in report, f"missing {k}"

try: ask(port, key(WRONG), "report"); sys.exit("answered a wrong code")
except (ConnectionError, InvalidTag): print("wrong code refused")

details = ask(port, key(CODE), "details")
print(details[:3000])
for k in ["# Phone", "Model: ", "# Android", "Fingerprint: ", "Android ID: ", "# Battery", "# Memory", "RAM: ", "# Network", "Address, ", "# Screens", "# Sensors", "Needs root"]:
    assert k in details, f"details lack {k}"
private(details, "details")
notice("Sent details to your iPhone")
logs = ask(port, key(CODE), "logs")
print(logs[:600])
assert logs.startswith("This app's own log only. Root is switched off.")
assert "Sent details to your iPhone" in logs
private(logs, "logs")
notice("Sent logs to your iPhone")

result = subprocess.run([sys.executable, os.path.join(os.path.dirname(__file__), "gatt_check.py"), CODE], timeout=150).returncode
if result == 77: print("::warning::Bluetooth was not tested: this emulator has no usable virtual radio")
elif result: sys.exit("the Bluetooth exchange failed")

assert ask(port, key(CODE), "ring") == "ok"
notice("Ringing for your iPhone")
assert ask(port, key(CODE), "quiet") == "ok"
notice("Stopped ringing")

adb("emu", "sms", "send", "5559999999", f"CellScope {CODE} ring")
time.sleep(5)
assert "Ringing" not in adb("shell", "dumpsys", "notification", "--noredact"), "rang for a stranger"
adb("emu", "sms", "send", PHONE, f"CellScope {CODE} locate")
notice("Texted your iPhone")
print("text request answered")
with open("android.png", "wb") as f: f.write(subprocess.run(["adb", "exec-out", "screencap", "-p"], capture_output=True).stdout)
tap("Stop sharing")
time.sleep(3)
assert "Location is shared" not in adb("shell", "dumpsys", "notification", "--noredact"), "still sharing"

# Switch the phone off and on with a screen lock set: sharing must return by itself before anyone unlocks it.
tap("Start sharing")
notice("Location is shared with your iPhone")
port, before = find()
adb("shell", "locksettings", "set-pin", "1234")
adb("reboot")
time.sleep(10)
subprocess.run(["adb", "wait-for-device"], timeout=180)
for _ in range(60):
    if adb("shell", "getprop", "sys.boot_completed").strip() == "1": break
    time.sleep(2)
notice("Location is shared with your iPhone", 45)
state = re.search(r"RUNNING_\w+", adb("shell", "dumpsys", "activity", "users"))
print("after the restart the user is", state.group(0) if state else "in an unknown state")
port, after = find(20)
assert int(value(after, "boots")) > int(value(before, "boots")), "the start was not counted"
print("shares again after a restart:", value(before, "boots"), "then", value(after, "boots"))
assert not re.search(r"FATAL EXCEPTION[\s\S]{0,200}" + re.escape(PKG), adb("logcat", "-d"))
print("all checks passed")
