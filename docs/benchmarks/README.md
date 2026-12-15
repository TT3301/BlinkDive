# Windows benchmarks

Run `python docs/benchmarks/results.py` with Python 3.9+ to rescore the recorded predictions offline. The script reads the two files below. It needs no model, network access or Windows installation.

## Find a control from pixels

The [Windows Find build](https://github.com/byte271/BlinkDive/commit/981112a7d879e8f0ee2c537d302f488a6ffe2e25) used local OCR and shape detection on Windows Server 2022, x64 Release. All 281 candidate trials used **zero model calls**. A hit means the returned center falls inside the expected rectangle. A missing prediction counts as a miss unless the target was absent.

| Run | Correct | Median | p95 |
| --- | ---: | ---: | ---: |
| Original descriptions before the change | 0/7 | 32 ms | 49 ms |
| Images in memory, 10 repeats | 70/70 | 29.17 ms | 39.02 ms |
| Foreground image window, 3 repeats | 21/21 | 54.63 ms | 75.74 ms |

The three runs use the same seven [Opensky screenshots](https://github.com/saadkamal/opensky/tree/647fc0ca4ef5788a09e205302eed31bd5a32a4dc/docs/screenshots), prompts and [corrected boxes](https://github.com/saadkamal/opensky/blob/647fc0ca4ef5788a09e205302eed31bd5a32a4dc/scripts/pointing.js). These examples informed development. Repetition measures timing variability on familiar inputs. It gives no estimate of performance across arbitrary apps.

The in-memory timer covers OCR and resolution. The foreground timer starts at `Review.PrepareAsync`, including UI Automation and capture of a window displaying the image. Both stop at the prediction, before drawing or input. The measurements exclude speech recognition. The p95 uses nearest rank.

Additional development cases include 35 resized images at 50–200%, other Opensky screens, BlinkDive bars in both themes and two WinForms layouts at four font sizes. The candidate hit 99/99 present targets and returned no location in 91/91 absent cases. The playback layout exposed four checkbox misses during tuning. The printer layout was added afterward. Font and image scaling simulate size changes on one display.

[Raw predictions](windows-find.jsonl) use PNG pixels for `point` and inclusive `[left, top, right, bottom]` edges for `box`. A null box means the target is absent. The seven original prompts use pixel coordinates recovered from the 0–1000 predictions with Opensky's rounding rule.

## Plan a single control from labels

The [task replay](windows-tasks.csv) compares the [baseline](https://github.com/byte271/BlinkDive/commit/37b457c) and [local task routing](https://github.com/byte271/BlinkDive/commit/228d316cece63ec180b33d1865789014d19b4869) with a local Qwen server. Each side received the same visible button names for each trial. There are 133 distinct requests across 224 trials, including repeated layouts and missing targets.

| Version | Correct | Model calls | Reported tokens | Mean planning time |
| --- | ---: | ---: | ---: | ---: |
| Baseline | 167/224 | 136 | 20,596 | 264.30 ms |
| Candidate | 206/224 | 69 | 10,476 | 129.74 ms |

An empty target requires the planner to stop. The candidate still selected 12 wrong controls and missed 6 targets. Planning starts with labels already available and ends at the proposed action or refusal. These trials measured neither screenshot localization nor actual clicks.
