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

1. Pair on current builds and enable optical file transfer. After pairing,
   disable the IP route between the devices. Use identical synthetic binary
   files at several sizes up to 128 KiB, including one that requires many
   frames. Record the original byte count and SHA-256 digest. Use equivalent
   framing, error recovery and integrity checks in both modes.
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
