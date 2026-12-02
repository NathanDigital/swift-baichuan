# The Baichuan protocol

What is publicly known about Baichuan, gathered by reading `neolink` and its recently active forks.
It is the starting map for this library, not a specification.

## Status of this document

- **Unverified unless marked.** A statement has been checked against our camera only where a "Verified against the camera" note says so. Each section gains such a note only once that has happened.
- **Source read:** `QuantumEntangledAndy/neolink` at `6e05e78` (2025-01-30), the maintained continuation of `thirtythreeforty/neolink`, plus its `dissector/` notes. Forks are listed under [Findings from forks](#findings-from-forks).
- **Licence boundary:** neolink is AGPL-3.0. This document records protocol facts (layouts, constants, sequences) in our own words. No neolink code is reproduced here and none may be ported into this repository.
- Where neolink's code and its own notes disagree, the code is followed and the disagreement is noted.
- All multi-byte integers are little-endian unless stated.

## Test hardware

The camera this library is developed against, as the Reolink app's Device Info screen showed it on 2026-12-02.

| Detail | Value |
|---|---|
| Model | Argus Eco Ultra (battery powered, 8MP) |
| Firmware version | `v3.0.0.4643_25042715` |
| Build number | `build 25042715` |
| Hardware version | `BIPC_560MIX16M35B238MP` |
| Config version | `v3.0.0.0` |
| Storage | 58.93 GB card |
| Network | Wi-Fi |

The device name, IP address, UID and MAC address are kept in the git-ignored `camera.local.env`, not here.

## Layers

| Layer | What it carries | Used when |
|---|---|---|
| TCP, port 9000 | A plain byte stream of BC messages | Mains-powered cameras and NVRs |
| BcUDP | A reliable, ordered byte stream built on UDP datagrams, set up by a discovery handshake | Battery cameras, and any camera reached through Reolink's servers |
| BC message | Header, optional "extension" XML, optional payload (XML or binary) | Always |
| BcMedia | Framed video and audio inside the binary payloads of video messages | Live video only |

Battery cameras such as the Argus line are expected to speak BcUDP only. Neolink first tries a TCP login on port 9000 and falls back to UDP discovery, which **requires the camera's UID**.

For the first goal (one still image), the path is: UDP discovery, BcUDP stream, login, snapshot request (message 109), logout, disconnect.

## BcUDP

Every datagram starts with a 4-byte magic that selects one of three kinds.

| Kind | Magic (bytes on the wire) | Purpose |
|---|---|---|
| Discovery | `3a cf 87 2a` | Obfuscated XML used to set up, keep alive and tear down a connection |
| Ack | `20 cf 87 2a` | Acknowledges data packets |
| Data | `10 cf 87 2a` | Carries a slice of the BC byte stream |

### Discovery datagram

| Offset | Size | Field |
|---|---|---|
| 0 | 4 | Magic |
| 4 | 4 | Payload length in bytes |
| 8 | 4 | Always 1 |
| 12 | 4 | Transaction id (`tid`) |
| 16 | 4 | Checksum of the obfuscated payload |
| 20 | n | Obfuscated XML |

- **Transaction id:** chosen by the sender of a request and echoed in the reply. Neolink uses a random value from 0 to 255. Two forks found that concurrent requests must not share one and that 0 should be avoided.
- **Obfuscation:** XOR with a 32-byte repeating keystream. The keystream is eight 32-bit words, each with the `tid` added, written out little-endian in order. The words are `0x1f2d3c4b 0x5a6c7f8d 0x38172e4b 0x8271635a 0x863f1a2b 0xa5c6f7d8 0x8371e1b4 0x17f2d3a5`. Encoding and decoding are the same operation.
- **Checksum:** computed over the obfuscated bytes. Neolink's notes give polynomial `0x04c11db7`, initial value 0 and no final XOR. From how the code drives its CRC library, this is the ordinary bit-reflected CRC-32 with the register starting at 0 and no final inversion. That reading is ours and needs checking against a capture.
- **XML:** a `<P2P>` root with exactly one child element naming the message. There is no XML declaration.

**Verified against the camera (2026-12-02):** the header layout, the obfuscation and the checksum. The camera accepted a `C2D_C` built this way, and its `D2C_C_R` and `D2C_HB` decoded to the XML below with checksums matching the bit-reflected CRC-32 (polynomial `0xedb88320` reflected), initial value 0, no final XOR. Four other CRC-32 variants did not match. The camera's replies put a newline after every tag. Its own `D2C_HB` used transaction id 426, so ids above 255 occur.

### Local discovery handshake

This is the only path needed on the LAN.

1. The client binds a UDP socket. Neolink picks a random port from 53500 to 53999 and enables broadcast.
2. The client sends `C2D_C` to the camera's address on ports 2018 and 2015, and to the broadcast addresses on the same ports.
3. The camera replies with `D2C_C_R` from the address and port that all later traffic uses.
4. The connection is open. The client starts heartbeats and can send data.

`C2D_C` (client to device, connect):

```xml
<P2P><C2D_C>
  <uid>CAMERA-UID</uid>
  <cli><port>CLIENT-UDP-PORT</port></cli>
  <cid>CLIENT-ID</cid>
  <mtu>1350</mtu>
  <debug>0</debug>
  <p>MAC</p>
</C2D_C></P2P>
```

- `cid` is a random signed 32-bit number the client invents. It can be negative.
- `p` names the client platform; `MAC` and `WIN` have been seen.

`D2C_C_R` (device to client, connect reply):

```xml
<P2P><D2C_C_R>
  <timer><def>3000</def><hb>10000</hb><hbt>60000</hbt></timer>
  <rsp>0</rsp>
  <cid>CLIENT-ID</cid>
  <did>DEVICE-ID</did>
</D2C_C_R></P2P>
```

- `did` is the camera's id for this connection.
- `rsp` is 0 on success; -3 has been seen on failure.
- `timer` is not understood. The names suggest a default timeout, heartbeat interval and heartbeat timeout in milliseconds.

Timing in neolink: a request is resent every 500 ms until answered, and abandoned after 15 s. The official app resends every 100 ms, which wakes a sleeping camera much sooner; see "Sleep and wake".

**Verified against the camera (2026-12-02), from one probe run with a throwaway script:**

- While asleep the camera does not answer ARP or ping, so the Mac could not send it a unicast datagram at all ("host is down"). 15 s of unicast `C2D_C` to ports 2018 and 2015 got nothing.
- Adding `C2D_C` broadcasts (to `255.255.255.255` and the subnet broadcast address, ports 2018 and 2015) got a `D2C_C_R` after 9.3 s and 19 sends at 500 ms. Which address and port did it is not established, nor is it proven that the broadcast woke the camera rather than something else.
- The reply came from the camera's own address, source port 23328, to the port the client sent from. `rsp` was 0, `cid` echoed ours, and the `timer` values were exactly those shown above.
- The camera repeated `D2C_C_R` twice more at 500 ms intervals with the same transaction id as the request, then sent a `D2C_HB` about 2.5 s after the first reply, before the client had sent any heartbeat.
- `C2D_DISC` sent to the reply port drew no answer within 0.5 s.

**Verified against the camera (2026-12-02), from the library's live test (`LiveCameraTests`):**

- A sleeping camera answered a `C2D_C` sent only to the limited broadcast address `255.255.255.255`, on ports 2018 and 2015; the subnet broadcast address is not needed.
- The client port was one the system chose, outside neolink's 53500 to 53999 range, and the camera answered to it.
- The handshake took 11.9 s from the first send.
- On macOS a send to the sleeping camera's own address fails with "host is down" (`EHOSTDOWN`). swift-nio closes a UDP socket on that error, so the library sends only to the broadcast address by default.

### Other discovery messages

| Element | Direction | Meaning |
|---|---|---|
| `C2D_HB` | Client to camera | Heartbeat carrying `cid` and `did`. Neolink sends one per second for the life of the connection. |
| `D2C_HB` | Camera to client | Heartbeat from the camera. |
| `C2D_DISC` | Client to camera | Disconnect, carrying `cid` and `did`. Sent after logout. |
| `D2C_DISC` | Camera to client | The camera is closing the connection. |
| `C2D_S` | Client, broadcast to port 2015 | "Who is there?" with the client's reply port. Per neolink's notes the camera answers on port 3000 with a binary blob holding its name, address, TCP port and UID. Neolink does not parse it. |
| `D2C_T`, `C2D_T`, `C2D_A`, `D2C_CFM` | Both | Used when the connection is arranged through Reolink's servers. Some cameras also send `D2C_CFM` before login. |
| `C2M_Q`, `M2C_Q_R`, `C2R_C`, `R2C_T`, `R2C_C_R`, `C2R_CFM`, `C2R_HB`, `R2C_DISC` | Client and Reolink servers | Remote lookup, NAT traversal and relay through `p2p.reolink.com` and its numbered siblings on port 9999. Out of scope for LAN use. |

### Data datagram

| Offset | Size | Field |
|---|---|---|
| 0 | 4 | Magic |
| 4 | 4 | Connection id (signed) |
| 8 | 4 | Always 0 |
| 12 | 4 | Packet id |
| 16 | 4 | Payload length |
| 20 | n | Payload |

- **Connection id:** the *recipient's* id. The client puts `did` in what it sends and sees `cid` in what it receives.
- **Packet id:** starts at 0 and increases by one per packet, separately in each direction.
- **Payload:** the next bytes of the BC stream. A BC message may span many packets and a packet may hold the end of one message and the start of the next. Neolink sends at most 1330 bytes of payload (1350 less the header).

### Ack datagram

| Offset | Size | Field |
|---|---|---|
| 0 | 4 | Magic |
| 4 | 4 | Connection id (signed), the recipient's |
| 8 | 4 | Always 0 |
| 12 | 4 | 0 normally; `0xffffffff` when nothing has been received yet |
| 16 | 4 | Id of the last packet received in order; `0xffffffff` when none |
| 20 | 4 | A latency-like number (see below) |
| 24 | 4 | Payload length |
| 28 | n | Payload |

- **Payload:** one byte per packet after the acknowledged id, 1 for received and 0 for missing, up to the highest packet seen. It is empty when nothing is out of order.
- **Latency field:** the official client appears to send an average interval between acks in microseconds, refreshed once a second, starting at 0. One fork reports the camera sizes its send window from this number and that a large fixed value (1,000,000) gave much higher throughput over a relay.
- Neolink's notes say the camera drops the connection if the payload grows to about 205 bytes.

### Reliability rules as neolink implements them

- The client sends an ack every 10 ms, matching the official client. Too few acks and the camera abandons the connection.
- The client resends every unacknowledged data packet every 500 ms.
- On receiving an ack, the client forgets every sent packet up to the acknowledged id, and any later one marked 1.
- Received packets are handed up strictly in order; packets that arrive early wait.
- If nothing arrives for 10 s the connection is treated as dead.

**Verified against the camera (2026-12-02), from one probe run that carried two short BC messages each way:**

- Data and ack datagrams have the layouts above. The camera's data and acks carried our `cid` as the connection id; ours carried its `did`.
- The camera acknowledged each data packet within about 20 ms; its acks had 0 at offsets 12 and 20 and no payload.
- It accepted an ack from us every 10 ms with a latency field of 0, and a `C2D_HB` every second.
- A 285 KB image arrived as 239 data packets in order with none lost, most carrying 1330 bytes, in about 0.6 s.
- The camera's acks sometimes carried a non-zero value (340, 724) at offset 20.
- Not yet exercised against the camera: loss, reordering and the ack payload.

## BC messages

### Header

| Offset | Size | Field |
|---|---|---|
| 0 | 4 | Magic, bytes `f0 de bc 0a` |
| 4 | 4 | Message id: which operation this is |
| 8 | 4 | Body length: everything after the header |
| 12 | 1 | Channel id: 0 for a standalone camera, the channel on an NVR |
| 13 | 1 | Stream type: 0 for the main ("clear") stream, 1 for the sub ("fluent") stream |
| 14 | 2 | Message number: chosen by the requester, echoed in replies |
| 16 | 2 | Response code, or the encryption request during login |
| 18 | 2 | Message class |
| 20 | 4 | Payload offset; present only for some classes |

Neolink's older notes describe bytes 12 to 15 as one "encryption offset" field. The code treats them as the three fields above and uses only the channel id byte as the cipher offset.

**Message class** decides the header length:

| Class | Header | Use |
|---|---|---|
| `0x6514` | 20 bytes | Legacy. Only the first login message. |
| `0x6614` | 20 bytes | Modern without payload offset. The camera's reply to the first login message. |
| `0x6414` | 24 bytes | Modern with payload offset. What neolink sends for every request after the first. |
| `0x0000` | 24 bytes | Modern with payload offset. Most replies from the camera. |

**Response code:** 0 in requests. In replies it follows HTTP: 200 for success, 400 for a bad request. Snapshot data uses 201 to mark the last piece.

**Other magics:** neolink also accepts `a0 cd ed 0f`, seen on some replies and described as the device-to-device form. One fork accepts an all-zero magic from one NVR firmware, and another skips a stray 4-byte prefix sent by one camera model.

### Body

The body is an optional extension followed by an optional payload.

- With a payload offset in the header, the first *offset* bytes are the extension and the rest is the payload.
- With an offset of 0, or no offset field, the whole body is payload.
- A body length of 0 is a header-only message, used for acknowledgements and simple requests.

**Extension:** XML with an `<Extension version="1.1">` root. It describes the payload. Known children:

| Element | Meaning |
|---|---|
| `binaryData` | 1 when the payload is binary |
| `channelId` | Channel the request is for |
| `userName`, `token` | Used by the ability query |
| `encryptLen` | With full AES, how much of a binary payload is encrypted |
| `checkPos`, `checkValue` | Seen on encrypted binary; purpose not established |
| `rfId` | PIR sensor id |

**Payload:** XML with a `<body>` root, or raw binary. Both XML forms start with `<?xml version="1.0" encoding="UTF-8" ?>`.

**Binary mode:** once a message carries `binaryData` set to 1, later messages with the same message number and no extension are also binary. Neolink tracks this per message number.

### Requests, replies and pushes

- The client numbers its requests with a 16-bit counter starting at 0. A reply carries the same message id and number.
- Long binary transfers arrive as many messages sharing one number.
- The camera also starts exchanges of its own. Neolink handles these by message id alone.

## Encryption

### Negotiation

The first login message carries the client's request in the response code field. The camera's reply carries its choice in the same field.

| Client sends | Meaning |
|---|---|
| `0xdc00` | No encryption |
| `0xdc01` | XOR scheme at most |
| `0xdc12` | AES at most. Neolink's default. |

| Camera replies | Meaning |
|---|---|
| `0xdd00` | No encryption |
| `0xdd01` | XOR scheme ("BCEncrypt") |
| `0xdd02` | AES for XML only |
| `0xdd12` | AES for XML and binary ("full AES") |

- Neolink rejects any other value. Its test data holds a reply of `0xdd03` from an Argus 2, a battery camera, with a nonce in a different format. Nothing in neolink or the forks handles it.
- One fork reports that firmware from November 2026 on an E1 ignores a first login message that does not ask for AES.

### XOR scheme

Each byte is XORed with a byte of the fixed key `1f 2d 3c 4b 5a 69 78 ff` and with the offset. For byte *i*, the key byte is at index *(offset + i) mod 8*. The offset is the header's channel id. The same operation encrypts and decrypts.

### AES

- **Cipher:** AES-128 in CFB mode with 128-bit feedback.
- **IV:** the 16 ASCII bytes `0123456789abcdef`.
- **Key:** join the login nonce, a hyphen and the plain-text password; take the MD5; write it as upper-case hex; use the first 16 characters as the key bytes.
- **State:** the cipher restarts from the IV for every message. The extension and the payload are each encrypted separately from a fresh start. One fork confirmed the per-message reset by disassembling the official client.

**Verified against the camera (2026-12-02):** all of the above. The key derivation, the IV and the fresh start for every extension and every payload decrypted the camera's messages and a whole image.

### What is encrypted

- Extension and XML payload: always, with the negotiated scheme.
- Login messages (id 1): never more than the XOR scheme, even after AES is chosen, because the nonce is still being exchanged.
- Binary payloads: sent in the clear, except under full AES when the extension carries `encryptLen`. Neolink then decrypts the payload and keeps only the first `encryptLen` bytes. Whether bytes beyond that are plain data or absent is not established.

## Login

1. **Client:** message id 1, class `0x6514`, empty body, with the encryption request in the response code field.
2. **Camera:** message id 1, class `0x6614`, response code `0xddXX`. The payload is XOR-encrypted XML holding the nonce.
3. **Client:** message id 1, class `0x6414`, same message number, with hashed credentials.
4. **Camera:** response code 200 and a `DeviceInfo` body on success. Anything else is a failure; a 400 with an empty body means bad credentials.

Step 2 payload:

```xml
<body><Encryption version="1.1"><type>md5</type><nonce>NONCE</nonce></Encryption></body>
```

Step 3 payload:

```xml
<body>
  <LoginUser version="1.1">
    <userName>HASH-OF-USERNAME</userName>
    <password>HASH-OF-PASSWORD</password>
    <userVer>1</userVer>
  </LoginUser>
  <LoginNet version="1.1"><type>LAN</type><udpPort>0</udpPort></LoginNet>
</body>
```

- **Hashes:** MD5 of the value joined directly to the nonce, as upper-case hex, cut to the first 31 characters.
- An older form of step 1 carries a 1836-byte body: two 32-byte fields with the MD5 hex of the user name and password (31 characters and a zero byte), then zeros. Neolink now uses it only to probe whether a TCP port answers.
- After login neolink asks for the user's abilities (message 151) and gates later requests on them.

**Verified against the camera (2026-12-02), from one probe run:**

- Step 1 with `0xdc12` drew a reply of class `0x6614` with a 20-byte header and response code `0xdd12` (full AES).
- The step 2 body was 158 bytes, XOR-encrypted with offset 0, and held the XML above preceded by the XML declaration and with a newline after each tag. The nonce was 29 characters.
- A step 3 message encrypted with the XOR scheme was understood: the camera answered it within 60 ms.
- The answer to wrong credentials is response code **401**, not 400, in a class `0x0000` message with a 24-byte header and payload offset 0. Its XOR-encrypted body is `<body><LoginErrInfo version="1.1"><remainTimes>9</remainTimes></LoginErrInfo></body>`.
- `remainTimes` implies the camera counts failed logins and locks out after a limit. Never retry a failed login automatically.
- The camera pushed nothing before the login completed.
- With the right password the hashes above are accepted: the answer is response code 200 with an XOR-encrypted body holding `DeviceInfo` and `StreamInfoList` (main stream 3840 by 2160, sub stream 896 by 512).
- The nonce began with the same four characters in two connections minutes apart; whether it changes per connection is not established.
- About a second after login the camera pushed messages 291, 234, 78 (`VideoInput`), 79 (`Serial`), 547 (`SirenStatusList`), 291 again and 252, all with message number 0 and class `0x0000`. Their XML is AES-encrypted. Ids 78, 79 and 547 are not in the table below.
- A logout sent as described below, AES-encrypted, drew response code 400. The library sends no logout and ends the connection with `C2D_DISC`.

**Logout** is message id 2 with the same `LoginUser` and `LoginNet` body, but with the user name and password in plain text. Neolink does not wait for a reply. On UDP, `C2D_DISC` follows.

## Operations relevant to a still image

### Snapshot (message 109)

Request: class `0x6414`, an extension holding `channelId`, and this payload:

```xml
<body>
  <Snap version="1.1">
    <channelId>0</channelId>
    <logicChannel>0</logicChannel>
    <time>0</time>
    <fullFrame>0</fullFrame>
    <streamType>main</streamType>
  </Snap>
</body>
```

- `streamType` is `main` or `sub`.

Reply, in two parts:

1. A message with the request's number, response code 200 and a `Snap` body holding `fileName` (such as `01_20230518140240.jpg`) and `pictureSize` in bytes.
2. One or more messages with id 109 and a **different message number chosen by the camera**. Each has an extension with `binaryData` set to 1 and a binary payload. Response code 200 means more follows; 201 marks the last one, whose payload may be empty.

The JPEG is the payloads joined in order.

**Verified against the camera (2026-12-02), main stream, under full AES:**

- The request above is answered. Extension and payload are each AES-encrypted.
- Every message of the reply, image data included, carried the **request's message number**, not one chosen by the camera, and class `0x0000`.
- The first message is the `Snap` body, with `channelId`, `fileName` (`01_20261202095801000.jpg`), `time`, `pictureSize` and `utcTime`. It arrived before any image data, about a second after the request.
- Image data came as messages of 10,000 payload bytes, each with an extension holding `binaryData` 1 and `encryptLen` equal to the payload length; the whole payload is AES-encrypted from a fresh start.
- The last message has response code 201, an extension with `encryptLen` 0 and no payload.
- The payloads joined are a valid 3840 by 2160 JPEG of exactly `pictureSize` bytes (285,517 and 288,318 in two runs).
- `streamType` `sub` is answered the same way with a smaller image (28,149 bytes).
- A battery request, a main-stream snapshot and a sub-stream snapshot were answered in turn on one connection, numbered 1, 2 and 3.

Three forks independently found that the image data can start arriving before the client has processed the first reply, so the client must be listening for any message 109 before it sends the request. They also reject a result shorter than `pictureSize` and cap the size they will accept.

### Keep-alive (message 234)

Verified only in part: the camera pushed a header-only 234 with message number 0 about a second after login. The answer below was sent and nothing went wrong, but a connection has not been held long enough to see what happens without it.

The camera sends this on UDP connections. Neolink answers with a header-only message of class `0x6414`, response code 200, and the same message number, channel and stream type.

### Battery (messages 252 and 253)

- **252:** pushed by the camera after login, and possibly on low battery. Body is a `BatteryList` of `BatteryInfo` entries.
- **253:** requested by the client with an extension holding `channelId` and no payload. Reply is one `BatteryInfo`.

**Verified against the camera (2026-12-02):**

- **252** arrives unasked about a second after login, as a `BatteryList` holding one `BatteryInfo`.
- **253** with an AES-encrypted extension holding `channelId` 0 and no payload is answered in about 70 ms. The reply has the request's message number and a body of `<body><BatteryInfo version="1.1">…</BatteryInfo></body>`, with no `BatteryList` around it.
- Values seen on mains power: `chargeStatus` `chargeComplete`, `adapterStatus` `adapter`, `voltage` 4181, `current` 0, `temperature` 23 and 24, `batteryPercent` 100, `lowPower` 0, `batteryVersion` 2. The units are not established; voltage looks like millivolts and temperature like degrees Celsius.

`BatteryInfo` fields: `channelId`, `chargeStatus` (`charging`, `chargeComplete`, `none`), `adapterStatus` (`solarPanel` seen), `voltage`, `current`, `temperature`, `batteryPercent`, `lowPower`, `batteryVersion`.

### Clock and general settings (messages 104 and 105)

Verified against the camera (2026-12-02) with the probe script; neolink supplied the field names and the sign of `timeZone`. The library does not implement the clock: it was built and then removed as not needed, and these notes are kept for reference.

- **104** with an extension holding `channelId` 0 and no payload is answered with:

```xml
<body>
  <SystemGeneral version="1.1">
    <timeZone>-36000</timeZone>
    <osdFormat>DMY</osdFormat>
    <year>2026</year><month>12</month><day>2</day>
    <hour>10</hour><minute>56</minute><second>33</second>
    <deviceId>0</deviceId>
    <timeFormat>1</timeFormat>
    <language>English</language>
    <deviceName>NAME</deviceName>
    <loginLock>1</loginLock>
    <lockTime>300</lockTime>
    <allowedTimes>10</allowedTimes>
  </SystemGeneral>
  <Norm version="1.1"><norm>NTSC</norm></Norm>
</body>
```

- `timeZone` counts seconds **west** of UTC: -36000 is ten hours east.
- The date and time fields are the camera's local wall clock **including daylight saving time**, which `timeZone` leaves out. In a UTC+10 zone during daylight saving the camera showed UTC+11 time with `timeZone` still -36000. Where the daylight saving setting lives is not established.
- Numbers are not zero-padded.
- **105** with the same extension and the `SystemGeneral` element alone, with its time fields changed, is answered with a header-only 200, and a 104 straight after shows the new time. Writing every field back as read kept the name and the rest.
- **A 105 sent in the first second after login is answered 400.** In one run writes at 0.18 s, 0.38 s and 0.62 s after the login reply were refused and those from 0.95 s on were accepted, with identical content. A client that sets the clock straight after login must wait or try again.
- `loginLock`, `lockTime` and `allowedTimes` look like the failed-login lockout: 10 attempts, then 300 seconds. That fits the `remainTimes` of 9 after one failure. The reading is ours and the lockout itself has not been tried.

### Daylight saving time (message 106)

Verified against the camera (2026-12-02), read only. The message is not in neolink; the `reolink_aio` project reads it.

- **106** with an extension holding `channelId` 0 and no payload is answered with:

```xml
<body>
  <Dst version="1.1">
    <enable>1</enable>
    <offset>1</offset>
    <startMonth>10</startMonth><startWeekIndex>1</startWeekIndex><startWeekday>Sunday</startWeekday>
    <startHour>2</startHour><startMinute>0</startMinute><startSecond>0</startSecond>
    <endMonth>4</endMonth><endWeekIndex>1</endWeekIndex><endWeekday>Sunday</endWeekday>
    <endHour>3</endHour><endMinute>0</endMinute><endSecond>0</endSecond>
    <version>1</version>
  </Dst>
</body>
```

- This is the rule behind the hour's difference noted under the clock: daylight saving is on, adds `offset` hours, and runs from the first Sunday of October at 02:00 to the first Sunday of April at 03:00.
- The camera holds no time zone name. The offset in message 104 and this rule are all it knows.
- The message that writes it is not established and nothing has been written.
- `weekIndex` is read as the occurrence of the weekday in the month, with 5 taken to mean the last. Only 1 has been seen, so that reading of 5 is a guess, as is the unit of `offset` being hours.
- Read that way, this rule and the offset in message 104 reproduce the time zone database's local time for Sydney at every quarter hour of 2026, except in the hour the clock shows twice.

### Infrared and status lights (messages 208 and 209)

Verified against the camera (2026-12-02); neolink supplied only the field names.

- **208** with an extension holding `channelId` 0 and no payload is answered with:

```xml
<body>
  <LedState version="1.1">
    <channelId>0</channelId>
    <ledVersion>2</ledVersion>
    <IRLedBrightness>100</IRLedBrightness>
    <state>auto</state>
    <lightState>open</lightState>
  </LedState>
</body>
```

- `state` is the infrared mode: `auto`, `open` (always on) or `close` (always off). `lightState` is the status light: `open` was seen; `close` is neolink's word for off and is not verified.
- **209** with the same extension and the whole `LedState` body, changed as wanted, is answered with a header-only 200. A 208 straight after shows the new `state`. All three modes were set and read back.
- The setting persists on the camera. The library reads the body, changes `state` and writes every field back, so fields it does not know are kept.
- `IRLedBrightness` is not in neolink; whether it can be written is not tested.

### Floodlight (messages 288, 289 and 291)

Verified against the camera (2026-12-02).

- **291** is sent unasked: `FloodlightStatusList` holding `FloodlightStatus` with `channel` and `status` (0 off, 1 on). After login it arrives twice, usually first with an empty list. It arrives again one to two seconds after the light changes, and not at all when a request changes nothing. Requesting 291 gives response code 405, so the push is the only source of the on/off state.
- **288** switches the light, with an extension holding `channelId` 0 and this payload; the answer is a header-only 200:

```xml
<body>
  <FloodlightManual version="1.1">
    <channelId>0</channelId>
    <status>1</status>
    <duration>180</duration>
  </FloodlightManual>
</body>
```

- `duration` is not understood. With a duration of 4 the light did not report off within 9 s. After the client disconnected with the light on, the next login reported it off, so the light does not outlast the connection by long.
- **289** with the extension and no payload returns the light's settings as `FloodlightTask`: `channel`, `alarmMode`, `enable`, `preview_auto`, `duration` (180), `brightness_cur` (80), `brightness_max` (100), `brightness_min` (1) and a `schedule` of `startHour`, `startMin`, `endHour`, `endMin`. The library does not use it yet.
- **438**, which neolink uses to read those settings, gives 405 on this camera. Writing them (290) is not tested.

### Sleep and wake

Neolink has no explicit wake message. A battery camera stays awake while a client is connected, so neolink saves power by disconnecting when idle and reconnecting on demand. How quickly a sleeping camera answers discovery is not documented.

**Verified against the camera (2026-12-02), from the official iOS app and a throwaway probe:**

- With the router's internet connection unplugged, the app showed a first image from a sleeping camera in under 2 s, so the wake is local and needs none of Reolink's servers.
- The app wakes the camera with the same `C2D_C` broadcast, sent to port 2015 only and never to 2018, two datagrams every 100 ms. Its bursts ended after 1.5 s and 2.0 s.
- The app's `C2D_C` has `<p>IOS</p>` and two more fields after it: an empty `<pl></pl>` and `<lver>3</lver>`. Each datagram came from a different source port, with one fixed port in `<cli><port>`. Its `tid` was above 100,000 and rose by 16 between connections, as did `cid` (by 16,000) and the port (by 16).
- How often the request is sent decides how soon a sleeping camera answers. Each trial followed 150 s of sending nothing, using the library's own `C2D_C`:

| Interval between sends | Time to `D2C_C_R` | Sends |
|---|---|---|
| 20 ms | 2.06 s | 103 |
| 50 ms | 1.58 s | 32 |
| 100 ms (four trials) | 1.72 s to 2.49 s | 18 to 25 |
| 200 ms | 2.09 s | 11 |
| 500 ms (two trials) | 7.17 s both times | 15 |

- So the camera needs about 2 s however fast the request is repeated, and something between 200 ms and 500 ms makes it far slower. Why is not established; it is not a count of datagrams.
- Port 2018 makes no difference: 100 ms and 500 ms gave the same times with and without it. The app's extra fields make none either (1.89 s with them).
- An awake camera answers ping, in 60 ms to 300 ms. One pinged every 8 s after a session was still answering minutes later, while cameras left alone for 150 s behaved as asleep. That suggests a ping holds it awake, but it has not been tested on its own.
- That the camera was asleep before each trial rests on the 150 s of silence and on the 500 ms trials being slow; nothing checked it directly.

## Live video

Not needed for a still, but it is the fallback if snapshot is refused: a key frame from the stream can be decoded into an image.

### Start and stop (messages 3 and 4)

Start is message 3, class `0x6414`, with this payload:

```xml
<body>
  <Preview version="1.1">
    <channelId>0</channelId>
    <handle>0</handle>
    <streamType>mainStream</streamType>
  </Preview>
</body>
```

| Stream | `streamType` | `handle` | Header stream type |
|---|---|---|---|
| Main | `mainStream` | 0 | 0 |
| Sub | `subStream` | 256 | 1 |
| Extern | `externStream` | 1024 | 0 |

- The camera replies 200 with an extension setting `binaryData` to 1, then sends binary messages with the same number.
- Stop is message 4 with the same `Preview` body less `streamType`.
- Forks note that a handle must not be reused until its stop has completed, and that one model stops streaming over TCP unless pinged (message 93) about once a second.

**Verified against the camera (2026-12-02), sub stream for six seconds, under full AES:**

- The start request above, AES-encrypted and with header stream type 1, is answered within 60 ms. Every message of the stream carries the request's message number, class `0x0000`, response code 200 and stream type 1.
- The first message has an extension with only `binaryData` 1 and a 32-byte payload in the clear: the info packet.
- After that each media packet arrives as one or two messages:
  1. An extension with `encryptLen`, `binaryData` 1, `checkPos` 0 and `checkValue`. The payload is exactly `encryptLen` bytes, AES-encrypted from a fresh start, and is the first 1024 bytes of the media packet, or all of it when shorter.
  2. For a longer packet, a second message whose extension has only `checkPos` 0 and `checkValue`, with neither `binaryData` nor `encryptLen`. Its payload is the rest of the packet in the clear.
- So only the first 1024 bytes of each media packet are encrypted, and a message without `binaryData` can still be binary once the stream has started.
- `checkValue` is the first four bytes of the decrypted payload read as a little-endian integer, such as `00dc` giving 1667510320. It reads as a check that decryption worked; that reading is ours.
- The camera sent keep-alive 234 about every two seconds and a battery push (252) during the stream. Each 234 was answered.
- Stop (message 4, same `Preview` body without `streamType`) is answered with a header-only 200. A few stream messages sent before the stop arrived after it.

### BcMedia framing

The binary payloads of message 3 form one continuous stream of media packets. Packet boundaries do not line up with message boundaries.

| Packet | Magic (ASCII) | Header after the magic |
|---|---|---|
| Info v1 | `1001` | Header size (32), width, height, one unknown byte, frame rate, start time and end time as six bytes each (year since 1900, month, day, hour, minute, second), two reserved bytes |
| Info v2 | `1002` | Same layout as v1 |
| Key frame | `00dc` | Codec (`H264` or `H265`), payload size, extra header size, microseconds, one unknown word, then the extra header whose first word is a POSIX time |
| Delta frame | `01dc` | Codec, payload size, extra header size, microseconds, one unknown word, then the extra header |
| AAC | `05wb` | Payload size as 16 bits, repeated |
| ADPCM | `01wb` | Payload size as 16 bits, repeated; then a 2-byte marker `00 01` and a 2-byte half block size; then DVI-4 data |

- Sizes are 32-bit unless stated.
- The first magic character of a video frame varies: neolink accepts `0` to `9` there (`00dc` to `90dc`, `01dc` to `91dc`). What the digit means is not established.
- Every payload is padded with zeros to a multiple of 8 bytes.

**Verified against the camera (2026-12-02), sub stream:** 178 packets parsed with the layouts above and no bytes left over between them.

- **Info:** magic `1002`, header size 32, 896 by 512, unknown byte 1, 15 frames a second, start and end time both the current local time.
- **Video:** codec `H264`, key frames `00dc` and delta frames `01dc`; no other leading digit was seen. Payloads are Annex B with start codes; a key frame begins with SPS and PPS (High profile, level 4.1). A key frame came every 30 frames, which is two seconds.
- **Frame header:** the "microseconds" word is a 32-bit timestamp that advanced 66,667 per frame. The unknown word was 19 throughout. A key frame's extra header is 8 bytes: a POSIX time in seconds, then a word that stayed `0x00c3012a`. Delta frames have no extra header.
- **Audio:** `05wb` packets of 519 bytes with both size fields equal, holding AAC with an ADTS header, about 15 a second.
- The whole stream ran at about 170 kbit/s.
- **Main stream (from the library's live test):** info packet 3840 by 2160 at 15 frames a second, codec `H265`, key frames every 30 frames, AAC audio alongside. 45 frames came to about 115 to 130 KB on a still scene.
- Not yet seen: ADPCM audio and info v1.

## Message ids

Ids neolink upstream uses:

| Id | Operation | Id | Operation |
|---|---|---|---|
| 1 | Login | 146 | Stream info list |
| 2 | Logout | 151 | Ability info |
| 3 | Start video | 190 | PTZ presets |
| 4 | Stop video | 199 | Support info |
| 10 | Talk ability | 201 | Talk config |
| 11 | Talk reset | 202 | Talk data |
| 18 | PTZ control | 208, 209 | Get, set LED state |
| 19 | PTZ go to preset | 212, 213 | Get, set PIR alarm |
| 23 | Reboot | 216, 217 | Set, get email task |
| 31 | Request motion events | 234 | UDP keep-alive |
| 33 | Motion event | 252 | Battery list (pushed) |
| 36, 37 | Set, get service ports | 253 | Battery info |
| 42, 43 | Get, set email | 263 | Play audio (siren) |
| 58 | Ability support | 288 | Floodlight manual |
| 59 | Update users | 290 | Floodlight tasks write |
| 80 | Version | 291 | Floodlight status (pushed) |
| 93 | Ping | 294, 295 | Get, set zoom and focus |
| 104, 105 | Get, set general (clock) | 438 | Floodlight tasks read |
| 109 | Snapshot | 114 | UID |
| 124 | Push notification info | 141 | Test email |

Added by the `MutuallyAssuredDeployment` fork, from disassembly of the official client: 5, 7, 8 (replay start, stop, alternate start), 13 to 16 (recording file lists), 56 and 57 (compression settings), 102 and 103 (disk list, format), 123 (replay seek), 142 (day records), 143 and 144 (download by time, stop), 175 (alarm video search), 381 (desktop replay).

Message 114 returns the UID once logged in, which only helps for cameras reachable over TCP.

## Findings from forks

Of the 27 most recently pushed forks, these change the protocol code. Dates are the last commit on the branch read.

| Fork (branch) | Date | What it adds to the picture |
|---|---|---|
| `JvdBBBB` (`fix/dc12-discovery`) | 2026-11-28 | New E1 firmware drops a first login message that does not request AES. |
| `penguincam` (`penguincam`) | 2026-11-15 | Discovery transaction ids must be unique per open request and non-zero. Subscribe to motion events before requesting them. |
| `0ry0n` (`fix/streaming-stability-and-protocol-compatibility`) | 2026-11-15 | Snapshot listener must be in place before the request. Bounds checks on extension and `encryptLen`. One stream per handle at a time. |
| `ptrmu` (`stakecam/native-snapshots`) | 2026-11-13 | Same snapshot race. Caps on body length, snapshot size and the UDP reorder window (4096 packets). |
| `szymonkaliski` (`dev`) | 2026-11-11 | Some cameras send a payload offset larger than the body length. |
| `tonyperkins` (`master`) | 2026-11-10 | Rejects implausible sizes. Treats any ping reply as alive. Camera time zone sign is inverted. Original E1 sends MPEG-2 ADTS audio. |
| `neolinkb500` (`b500-tcp-ping`) | 2026-11-08 | B500 stops sending video over TCP unless pinged about once a second. |
| `rubioAl` (`vigia`) | 2026-11-06 | A generic "send this message id, return raw XML" command; an unknown extension need not end the connection. |
| `MutuallyAssuredDeployment` (`master`) | 2026-11-06 | AES state resets per message (from disassembly). Replay, download and disk message ids. A stray 4-byte prefix before the magic on E1. |
| `victorpicaud` (`master`) | 2026-10-27 | Resynchronises to the next header after corruption. Body cap of 16 MiB. Bounded reliable UDP that gives up on a packet that never arrives. Same snapshot race. Probes TCP with the configured credentials, since failed factory-default logins can be counted against the client. |
| `gxmonto` (`univms`) | 2026-10-23 | The ack latency field controls the camera's send rate. Zeroed magic from one NVR. A push can arrive AES-encrypted before login finishes. |
| `vertoforce` (`master`), `kempson`, `alxlg13` | 2026-10-21 and earlier | Talk-back pacing and parser tolerance; nothing that changes the wire format above. |

A theme across forks: upstream neolink trusts lengths from the wire and can panic or stall on bad input. Our parser must bound every length before allocating and must survive any byte sequence.

## Open questions for our camera

These decide the first implementation and can only be answered by the test camera.

1. **UID.** Local discovery needs it. The app shows it under Device Info, and ours is kept in the git-ignored `camera.local.env`. Still open: can it be learned on the LAN from the `C2D_S` broadcast reply?
2. **Discovery ports.** Partly answered: a sleeping camera cannot be reached by unicast at all, and answers a broadcast to `255.255.255.255`. The official app broadcasts to port 2015 only, and leaving out 2018 changed nothing. Still open: whether anything listens on 2018, and whether an awake camera answers unicast.
3. **Encryption mode.** Answered: `0xdd12` (full AES) to a `0xdc12` request.
4. **Snapshot support.** Answered: yes to both.
5. **Checksum.** Answered: bit-reflected CRC-32, initial value 0, no final XOR.
6. **Sleep.** Partly answered: a sleeping camera answers broadcast discovery in about 2 s when the request is sent every 100 ms, as the official app does, and the library now does the same. Sent every 500 ms it took 7.2 s, 9.3 s, 11.9 s and 19.8 s, and once did not answer within 15 s; the library waits 30 s. Still open: how soon it sleeps again after a disconnect, and whether a ping keeps it awake.
7. **Ack behaviour.** Partly answered: an ack every 10 ms with a latency value of 0 works. Still open: how few acks it tolerates.
8. **Logout.** What form of message 2 does it accept, and does skipping it matter?
9. **Failed logins.** Partly answered: the general settings hold `allowedTimes` 10 and `lockTime` 300, which suggest a 300-second lock after ten failures. Still open: whether that is what happens, and what resets the count.
10. **Daylight saving time.** Answered for reading: message 106. Still open: which message writes it.
