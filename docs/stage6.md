# Stage 6 measurements

Compared reliability build `e2910e0` with `57f3663` on x86-64 Linux, Btrfs, Git 2.55.0 and MESS `5acdc0e`. Each cell shows median milliseconds and the range across three runs after a warm-up. Lower is faster. The edited case changes one file.

| Fixture | Operation | Clean baseline | Clean candidate | Edited baseline | Edited candidate |
|---|---|---:|---:|---:|---:|
| repos:10 | preview | 272 (272–278) | 149 (148–156) | 267 (256–268) | 157 (145–158) |
| repos:10 | run | 744 (726–760) | 614 (611–614) | 776 (764–782) | 613 (585–615) |
| repos:10 | snapshot | 1041 (1036–1061) | 788 (770–794) | 1038 (1029–1070) | 832 (830–841) |
| repos:10 | cleanup | 20 (20–25) | 22 (21–24) | 18 (18–19) | 21 (21–21) |
| repos:100 | preview | 2069 (2049–2275) | 821 (799–826) | 2216 (2211–2229) | 819 (799–822) |
| repos:100 | run | 4357 (4315–4363) | 1842 (1840–1894) | 4458 (4370–4604) | 1860 (1852–1860) |
| repos:100 | snapshot | 6185 (6170–6487) | 2803 (2781–2808) | 6964 (6886–7523) | 2807 (2799–2824) |
| repos:100 | cleanup | 75 (71–76) | 64 (63–64) | 110 (92–124) | 66 (63–67) |
| files:10000 | preview | 1306 (1287–1307) | 1160 (1148–1183) | 1308 (1291–1320) | 1395 (1259–1399) |
| files:10000 | run | 2811 (2791–2939) | 2585 (2546–2600) | 2807 (2804–2811) | 2796 (2616–2917) |
| files:10000 | snapshot | 10307 (10295–10373) | 8305 (8259–8327) | 10275 (10264–10387) | 8531 (8512–8842) |
| files:10000 | cleanup | 1449 (1442–1535) | 1666 (1640–1707) | 1466 (1459–1469) | 1566 (1547–1609) |

See the [method](audit.md) and [raw JSON Lines](stage6.jsonl) for individual samples, peak memory, Git invocation counts and logical reads. Some baseline runs overlapped build verification. These are local observations. Small differences and overlapping ranges are inconclusive.

## Alternating runs

Some separate runs differed in host load, so a follow-up used both executables on the same edited fixture with no Git counting wrapper. Each operation had one warm-up per build, followed by four samples per build with the order reversed each round. The preview JSON matched byte for byte. Snapshot runs reported matching source hashes and no input or copy drift.

| Fixture | Command | Baseline ms | Candidate ms | Time saved |
|---|---|---:|---:|---:|
| 100 projects | preview | 1155 | 650 | 43.8% |
| 100 projects | snapshot | 4069 | 2387 | 41.3% |
| 10,000 files | preview | 1471 | 1242 | 15.6% |
| 10,000 files | snapshot | 11083 | 8881 | 19.9% |

YOLO now inspects up to four repositories concurrently, resolves ownership by walking ancestors, and reads command output in bounded chunks. It verifies the copied tree against the digest captured before copying, then observes the source again before execution. These timings compare the changes together. They cannot isolate each change's contribution.

Explicit cleanup on the 10,000-file fixture took longer in the separate runs. The clean median rose by 15% and the edited median by 7%. Cleanup uses the same safety checks in both builds. The alternating test did not measure cleanup independently. Keep this as a follow-up measurement.

The raw file ends with four additional records containing the alternating samples in milliseconds. The larger 1,000-project and 100,000-file profiles remain opt-in.
