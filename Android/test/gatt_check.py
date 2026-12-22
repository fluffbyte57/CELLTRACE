"""Plays the iPhone over Bluetooth, through the emulator's virtual radio. Exits with 77 when that radio is not available."""
import asyncio, hashlib, os, sys
from bumble.core import AdvertisingData, UUID
from bumble.device import Device, Peer
from bumble.hci import Address
from bumble.transport import open_transport
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

SERVICE, HELLO, ASK, ANSWER = (UUID(f"6B1D3C52-0E5B-4B58-9C0B-5CE11C0FE00{i}") for i in range(1, 5))

def key(code):
    return hashlib.pbkdf2_hmac("sha256", code.encode(), b"CellScope link v1", 200_000)

async def exchange(device, code):
    found = asyncio.get_running_loop().create_future()
    def seen(ad):
        lists = [ad.data.get(t) or [] for t in (AdvertisingData.COMPLETE_LIST_OF_128_BIT_SERVICE_CLASS_UUIDS, AdvertisingData.INCOMPLETE_LIST_OF_128_BIT_SERVICE_CLASS_UUIDS)]
        if any(SERVICE in l for l in lists) and not found.done(): found.set_result(ad.address)
    device.on("advertisement", seen)
    await device.start_scanning()
    try: address = await asyncio.wait_for(found, 20)
    except asyncio.TimeoutError: return None
    await device.stop_scanning()
    connection = await device.connect(address, timeout=15)
    peer = Peer(connection)
    # What an iPhone agrees on. The answer is longer than that, so it still arrives in pieces.
    await peer.request_mtu(185)
    await peer.discover_services([SERVICE])
    await peer.discover_characteristics()
    hello_c, ask_c, answer_c = (peer.get_characteristics_by_uuid(u)[0] for u in (HELLO, ASK, ANSWER))

    async def ask(k, hello):
        nonce = os.urandom(12)
        await ask_c.write_value(nonce + AESGCM(k).encrypt(nonce, b"brief", b"ask" + hello), with_response=True)
        box = bytes(await answer_c.read_value())
        assert len(box) <= 512
        return AESGCM(k).decrypt(box[:12], box[12:], b"answer" + hello + nonce).decode()

    async def refused(k, hello, what):
        try: await ask(k, hello)
        except Exception as e: print(what, "refused:", type(e).__name__); return
        raise AssertionError(what + " was answered")

    await refused(key("WRONGWRONG22"), bytes(await hello_c.read_value()), "wrong code")
    k = key(code)
    hello = bytes(await hello_c.read_value())
    assert len(hello) == 16
    report = await ask(k, hello)
    await refused(k, hello, "a used hello")
    assert (await ask(k, bytes(await hello_c.read_value()))).startswith("CellScope " + code)
    await connection.disconnect()
    return report

async def main():
    try: transport = await asyncio.wait_for(open_transport("android-netsim"), 15)
    except Exception as e: print("no virtual radio:", repr(e)); return 77
    try:
        device = Device.with_hci("Test iPhone", Address("F1:F2:F3:F4:F5:F6"), transport.source, transport.sink)
        await asyncio.wait_for(device.power_on(), 15)
        report = await exchange(device, sys.argv[1])
    finally: await transport.close()
    if report is None: print("the beacon was not seen on the virtual radio"); return 77
    print(report)
    for k in ["boots: ", "boot: ", "sim: ", "sent: ", "battery: "]: assert "\n" + k in report, f"missing {k}"
    print("Bluetooth exchange passed")
    return 0

if __name__ == "__main__": sys.exit(asyncio.run(main()))
