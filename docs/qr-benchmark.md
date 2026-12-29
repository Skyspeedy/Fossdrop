# Screen-to-camera file transfer benchmark

**Real-camera success and performance: UNVERIFIED.** Starting with 0.5.1,
Android, Windows and Linux can display black-and-white or multicolour file QR
sequences; Android can scan both. Automated tests decode synthetic camera
frames and verify file reconstruction, but do not measure real-camera success
or throughput. The pairing QR screenshot test exercises a separate feature.

## Question

Can a camera recover more **verified file bytes per second** from a sequence
of multicolour QR frames than from black-and-white QR frames? Colour must
carry additional data for this experiment. Both variants must carry the file
itself through the camera, with no file bytes supplied over IP.

## Matched trials

1. Enable optical file transfer without pairing. Use identical synthetic binary
   files at several sizes up to 128 KiB, including one that requires many
   frames. Record the original byte count and SHA-256 digest. Use equivalent
   framing, error recovery and checksum checks in both modes. The checksum is
   unkeyed and does not authenticate the sender.
2. Use the same screen, camera, symbol dimensions, brightness, distance,
   angle and lighting for each matched pair. Record frame rate, payload per
   frame, redundancy, device models and app builds. Vary lighting and angle
   across trials. Alternate which mode runs first and swap phone roles.
3. Start each run with an empty receiver and the camera ready. Time from the
   first displayed file frame through reconstruction and SHA-256 verification.
   Include repeated frames, recovery and retries. Compare the result byte for
   byte with the source. Record missing and duplicate frames, timeouts and
   incorrect files. Use the same predeclared timeout for both modes per size.
4. Report successes out of all attempts, median and 95th-percentile completion
   times for successful runs, and total verified original bytes divided by
   total elapsed seconds across **all** attempts. Failed attempts contribute
   time but zero verified bytes. Count each completed file only once per run.

Only claim a speed improvement if real devices show a repeatable throughput
gain without reduced completion rates or incorrectly accepted files. A higher
theoretical capacity per frame alone is insufficient.

## Optional two-phone calibration

Planned for M5. On two Android phones, choose **Calibrate**, connect over LAN or
Wi-Fi Direct, and hold the devices as you normally would for a transfer, in the
lighting you expect to use. Run both directions: one phone's screen and the
other phone's camera form a different setup when their roles are reversed.
Wi-Fi carries readiness, candidate settings and result summaries. The scanner
must reconstruct the entire synthetic payload from camera-read QR frames and
verify its digest before the attempt counts as a success.

Start with a readable baseline. Try a bounded set of combinations of colour
mode, symbol density, display frame rate, QR error correction and supported
camera capture resolutions. Record decode time and dropped frames to catch
settings that send frames faster than the receiver can process them. Repeat
the strongest candidates in matched conditions. Prefer settings that meet the
completion reliability target, then rank by verified KB/s (1 KB = 1,000 bytes)
across all attempts. Failed attempts contribute time and zero verified bytes.

Save profiles locally by peer and direction, with the tested settings,
reliability, throughput and QR format version. Let users recalibrate or delete
profiles. When offline, the user can select a saved profile and start on a
slightly slower or easier-to-read tested preset. Suggest recalibrating when
repeated scans stall or fail, or when a camera, screen or QR format change is
detected. If no usable profile exists, use the standard QR settings.

If scans stall, offer **Safe mode**, including a manual sender control for
offline use. Use slower, less dense black-and-white frames with stronger error
correction where supported. The presentation can change, but the manifest and
logical block IDs must stay stable so the receiver keeps verified progress.
Check this on two real phones by switching mid-transfer, completing the same
file and verifying the final digest. Also test without a profile and with Wi-Fi
off. Calibration performance and safe-mode behaviour are **UNVERIFIED**.
