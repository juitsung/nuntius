# Connecting to older Asterisk (chan_sip)

The app's defaults already work with older versions of Asterisk: it uses only the G.711 (ulaw/alaw), G.722, and GSM codecs,
with ICE, STUN, and AVPF off. On the PBX side, check the following.

## 1. Check the version and SIP channel driver

Run these on the PBX server:

```bash
asterisk -rx "core show version"
asterisk -rx "module show like chan_sip"
asterisk -rx "module show like pjsip"
asterisk -rx "sip show peers"        # For chan_sip
```

## 2. Sample test extension in sip.conf (chan_sip)

```ini
[general]
udpbindaddr=0.0.0.0:5060
srvlookup=no
; Messaging (SIP MESSAGE) requires Asterisk 10 or later
accept_outofcall_message=yes
outofcall_message_context=messages

[1001]
type=friend
host=dynamic
secret=EXTENSION_PASSWORD
context=from-internal      ; Use your PBX's actual dialing context
disallow=all
allow=ulaw
allow=alaw
allow=g722
allow=gsm
nat=force_rport,comedia    ; On very old versions, use nat=yes
qualify=yes
directmedia=no             ; On very old versions, use canreinvite=no
dtmfmode=rfc2833
```

After making changes, run `asterisk -rx "sip reload"`.

## 3. Dialplan for relaying messages (extensions.conf, Asterisk 10+)

```ini
[messages]
exten => _X.,1,Set(TO=${CUT(MESSAGE(to),@,1)})
 same => n,MessageSend(sip:${EXTEN},${MESSAGE(from)})
 same => n,Hangup()
```

Asterisk 1.8 and earlier don't support out-of-call MESSAGE, so messaging won't work (calls aren't affected).

## 4. Troubleshooting

| Symptom | Possible cause |
|---|---|
| Stuck on "Registering…" | Local Network access isn't allowed on the iPhone; the phone is on a different subnet (guest Wi‑Fi, VPN); the VM's network is set to NAT instead of Bridged; a firewall is blocking UDP 5060 |
| Registration fails with 401/403 | Wrong username or password, or the extension has `permit/deny` IP restrictions |
| Outgoing calls fail with 488 Not Acceptable | Codec mismatch: the extension needs `allow=ulaw` or `alaw` |
| Call connects but there's one-way audio | The RTP ports (10000–20000/UDP by default) are blocked, or `nat=force_rport,comedia` / `directmedia=no` is missing |
| Calls drop after about 30 seconds | The ACK isn't getting through, which is usually also a NAT configuration issue |

To debug, run `asterisk -rvvv`, then `sip set debug on`. Register or place a call from the phone and check the output.

## 5. Extension status (BLF) and call pickup

The app's Extensions tab sends a `SUBSCRIBE` (`Event: dialog`, RFC 4235) for each monitored extension.
The PBX replies with a `NOTIFY` (`application/dialog-info+xml`) based on the **hint** in the dialplan. The lights work like this:

| PBX reports | Light |
|---|---|
| `<state>terminated</state>` or no `<dialog>` | 🟢 Idle |
| `<state>early</state>` (`direction="recipient"`) | 🔴 Flashing red: ringing (can be picked up) |
| `<state>confirmed</state>` (including on hold) | 🔴 Busy |
| Subscription failed (404, 489, etc.) or not registered yet | ⚪ Gray: offline/unknown (the card shows the reason code) |

Note: for an unregistered extension (UNAVAILABLE), chan_sip's dialog-info usually also reports `terminated`, so an extension that's offline may show as idle.

### 5.1 sip.conf

```ini
[general]
allowsubscribe=yes          ; Allow SUBSCRIBE (yes is the default; no returns 489 Bad Event)
subscribecontext=blf-hints  ; Context to search for hints when subscribing (can also be set per extension)
notifyringing=yes           ; Also send NOTIFY when ringing (otherwise ringing shows as idle)
notifyhold=yes              ; Send NOTIFY when on hold
callcounter=yes             ; Track call counts so "busy" can be reported (on older versions, use call-limit=10 / limitonpeers=yes)

[146]
type=friend
; ...existing settings...
subscribecontext=blf-hints  ; Set per extension if it's not in [general]
callcounter=yes             ; Or call-limit=10
pickupgroup=1               ; For group pickup (*8); extensions must be in the same group to pick up each other's calls
callgroup=1
```

### 5.2 extensions.conf: hints and call pickup

```ini
[blf-hints]
exten => 146,hint,SIP/146
exten => 196,hint,SIP/196
exten => 198,hint,SIP/198
; Add a whole range at once (only on Asterisk 1.8+ versions that support pattern hints; if you're not sure, list them one by one)
; exten => _1XX,hint,SIP/${EXTEN}

[from-internal]                         ; Context the extensions dial from
include => blf-hints                    ; If subscribecontext is from-internal, you can put the hints directly here
; Directed pickup: by default the app dials "** + extension number", e.g., **196
exten => _**X.,1,Pickup(${EXTEN:2}@from-internal)
 same => n,Hangup()
```

The group pickup code is in `features.conf`:

```ini
[general]
pickupexten = *8            ; Goes in [general] on Asterisk 12+; same place on older versions
```

You can change the app's pickup codes in "More → Pickup Settings" (directed pickup prefix and group pickup code), or provision them with `pickup=` and `gpickup=` in the QR code.
If your PBX runs FreePBX, the defaults are `**` + extension number for directed pickup and `*8` for group pickup, which match the app's defaults.

After making changes:

```bash
asterisk -rx "sip reload"
asterisk -rx "dialplan reload"
```

### 5.3 Verify

```bash
asterisk -rx "core show hints"         # Should list 196@blf-hints: SIP/196  State:Idle  Watchers 1
asterisk -rx "sip show subscriptions"  # Should show the app's extension (e.g., 146) subscribed to 196 and 198, with Type dialog-info+xml
asterisk -rx "sip show inuse"          # Shows whether callcounter/call-limit is working
```

If `Watchers` is 0 or `sip show subscriptions` is empty, the app hasn't subscribed successfully. Go to "More → Diagnostics Log" and find the reason code in the `BLF` entry for the terminated subscription (log entries are in Chinese):

| Reason | What to do |
|---|---|
| 404 Not Found | There's no hint for that extension in `subscribecontext` |
| 489 Bad Event | `allowsubscribe=no`, or the PBX doesn't support dialog events |
| 401/403 | Authentication failed, or the extension's `permit/deny` is blocking it |
| Light stays gray with no reason | The PBX isn't responding to SUBSCRIBE: use `sip set debug peer 146` to see whether it's arriving |
| Light stays green while ringing | `notifyringing=yes` isn't set |
| Light stays green during a call | `callcounter=yes` (or `call-limit`) isn't set |
| Light sometimes gets stuck on an old status | Turn on "More → Extension Status (BLF) → Auto-refresh" (60 seconds by default). The app periodically resends SUBSCRIBE within the existing subscription (`Expires: 300`), and the PBX replies with a NOTIFY containing the current state. Subscriptions lost when the PBX restarts are also rebuilt automatically. `subminexpiry` can't be greater than 300 |


## 6. Voicemail (MWI)

After registering, the app sends a `SUBSCRIBE` (`Event: message-summary`) to check the message count. It also accepts unsolicited `NOTIFY` messages from the PBX.
The voicemail button in the upper-right corner of the Keypad tab shows the number of new messages. Tap it to call the voicemail number (`*97` by default; change it in "More → Voicemail").

### 6.1 sip.conf

```ini
[146]
; ...existing extension settings...
mailbox=146@default        ; Matches the mailbox in voicemail.conf; without this line, the PBX won't report message counts
subscribecontext=blf-hints ; Can be shared with BLF
```

Keep `allowsubscribe=yes` (the default) in `[general]`. After making changes, run `asterisk -rx "sip reload"`.

### 6.2 voicemail.conf and dialplan

```ini
; voicemail.conf
[default]
146 => 1234,Extension 146
```

```ini
; extensions.conf (the context the extension is in)
exten => *97,1,Answer()
 same => n,VoiceMailMain(${CALLERID(num)}@default)
 same => n,Hangup()

; Send unanswered calls to voicemail (in your existing dialing rules)
exten => 146,1,Dial(SIP/146,20)
 same => n,VoiceMail(146@default,u)
 same => n,Hangup()
```

### 6.3 Verify

```bash
asterisk -rx "voicemail show users"      # NewMsg count for 146
asterisk -rx "sip show peer 146" | grep -i mailbox
asterisk -rx "sip show subscriptions"    # Should show 146 with Type mwi (or message-summary)
asterisk -rx "sip notify clear-mwi 146"  # Test: makes the PBX send one NOTIFY (requires clear-mwi in sip_notify.conf)
```

If "More → Voicemail" in the app shows "Can't get message status", check the reason:

| Reason | What to do |
|---|---|
| Not Found (404) | The extension has no `mailbox=` setting, or the mailbox doesn't exist |
| Bad Event (489) | `allowsubscribe=no`, or the PBX doesn't support message-summary |
| Forbidden (403) | The extension's `permit/deny` or authentication is blocking it |
| Stuck on "Checking…" | The PBX isn't responding: use `sip set debug peer 146` to see whether SUBSCRIBE is arriving |

Even if the subscription is rejected, you can still call the voicemail number to listen to messages.
