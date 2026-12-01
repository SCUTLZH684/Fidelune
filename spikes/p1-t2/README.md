# Fidelune libmpv iOS 验收

本工程用于播放本地音频、执行实时音频链路诊断，以及在 iPhone 与 USB DAC 上集中验收。操作与证据口径见 [libmpv 交付报告](../../docs/verification/P1_T2_LIBMPV_DELIVERY_REPORT.md)。旧版实验和原始证据见 [阶段 1 实测报告](../../docs/verification/PHASE1_POC_REPORT.md)。

## 签装与取证

1. 用 Sideloadly 通过 USB 给已核验的设备 IPA 签名安装。应用名称为 **Fidelune libmpv**，Bundle ID 为 `io.github.scutlzh684.fideluneP1t2`。
2. 在「集中验收」先执行自动校验，再顺序完成七个真机用例。先调低监听音量。应用禁止 DoP 输出，DSF/DFF 走 PCM。
3. 在「报告导出」保存汇总及 JSONL。要复查 PCM 文件回读，导出到「文件 → 我的 iPhone → Fidelune libmpv → PcmEvidence」。导入自己的音频使用同目录下的 `Music` 文件夹。
4. 需要 USB 日志时，运行 `python -m pymobiledevice3 syslog live --process-name Runner --match FIDELUNE_LIBMPV`。应用也将同类事件写入 `fidelune-libmpv-diagnostics.jsonl`。

## 回归与构建

在工程目录执行以下命令。生成器要求 FFmpeg、FFprobe 和 libmp3lame。iOS 构建另外要求 macOS、Xcode、Meson、Ninja、pkg-config 和锁定的 Flutter 3.44.0。

```bash
python3 tools/fixtures.py
python3 -m unittest discover -s tools -v
cc -std=c11 -O2 -Wall -Wextra -Werror tools/mpv/fidelune_output.c tools/mpv/test_output.c -o /tmp/fidelune-output-test
/tmp/fidelune-output-test
bash tools/build_mpv_ios.sh "$(mktemp -d)"
flutter config --no-enable-swift-package-manager
flutter pub get --enforce-lockfile
flutter analyze --no-pub
flutter test --no-pub
flutter build ipa --release --no-codesign --no-pub
```

[GitHub Actions](https://github.com/SCUTLZH684/Fidelune/actions/workflows/p1-t2-ios.yml) 同时运行真实 libmpv 的 iOS 模拟器测试，并将设备 IPA 和符号以 QA 公钥加密。Windows 可使用 `tools/verify_qa_artifact.py` 解密，核对 GitHub 制品 ZIP、源码提交、IPA、符号、动态框架与包内逐个夹具的校验值。指令参数可通过 `python tools/verify_qa_artifact.py --help` 查看。对应私钥应继续留在本机 QA 目录。

使用同构建的参考素材，经 `python tools/compare_pcm.py pcm24 <回读 WAV>`、`gap` 或 `gap96` 逐帧比对。该证据覆盖 libmpv 文件输出。真实 DAC 的数字样值和物理接缝需要独立采集和对齐。
