# Pairing QR benchmark

**Status: UNVERIFIED.** No physical-camera comparison has been run. The
shipping baseline is standard black-on-white QR with a white border. Android
uses the QR-only ZXing scanner; Windows and Linux open an image with a
luminance-based decoder. The screenshot round-trip checks compatibility with
the desktop decoder; it does not measure focus, glare or scan speed.

Changing only the ink colour leaves the same QR payload and module count. The
camera and desktop readers decode brightness, so recolouring can reduce
contrast and has no built-in speed advantage. A format that packs different
data into separate colour channels would need a different decoder; it cannot
replace a QR that the current readers understand. Evaluate an alternate format
in a separate, explicitly enabled experiment if a candidate is available.

## Physical-device procedure

1. Compare the shipping QR with one candidate at a time. Use the same
   invitation format and exact payload per matched trial, displayed at the
   same physical size on the same screen. Keep the screen brightness and quiet
   zone fixed. Record the app/decoder builds, phone models and OS versions,
   screen setup, distance and lighting. Use dummy payloads for timed trials;
   confirm the winning candidate separately with fresh live invitations.
2. Use at least two Android camera models. Test straight-on and angled views,
   normal and dim light, and glare, at both near and farther distances. Keep
   framing and camera settings matched. Randomize baseline/candidate order and
   run at least 30 trials per variant per device and condition. Use the normal
   scanner pipeline, with the camera already running and the frame initially
   clear of the code. Report cold scanner startup separately if measured.
3. Time from first visibility of the full symbol in the camera feed to the
   first exact decoded invitation. Count no decode within five seconds and
   wrong decodes separately; record five seconds for timed-out trials in the
   timing summary so slow or failed scans cannot improve the reported numbers.
   Report trial counts, median and 95th-percentile latency, exact-decode rate,
   timeouts and wrong payloads per device and condition. Keep network discovery
   and confirmation outside this timing interval.
4. Set the minimum useful improvement before collecting data. Require a
   repeatable improvement in median and tail latency that meets that threshold,
   without a drop in exact-decode rate or any wrong payloads, before considering
   a new default. Also verify desktop PNG and JPEG import for any replacement,
   plus the eight-digit fallback and live pairing. Confirm the full pin and
   code are preserved and that expiry, single use and confirmation on both
   devices still work. Record the results before changing the default.
