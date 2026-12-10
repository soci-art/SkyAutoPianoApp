import Perception
import SwiftUI

/// First-run tutorial setup (spec items 8 and 10): after the setup
/// pages, before the main app. The header always shows the live
/// connection state (loopback VPN found / device paired). The first
/// step is pairing; the rest is manual — plain-language
/// instructions with the exact settings paths, nothing automatic.
/// (1.0.3(2): the automatic path went with the Assistive Dot page.)
///
/// The tutorial no longer gates the first launch (the whole setup
/// gate was removed, NATIVE-PLAN §5): it is simply a page that stays
/// re-enterable from Settings.
struct TutorialSetupView: View {
    var onFinish: () -> Void

    private let pairing = PairingStore.shared
    private let platform = Platform.shared

    private var vpnConnected: Bool {
        platform.device.tunnelFound == true
    }

    var body: some View {
        WithPerceptionTracking {
            Form {
                Section("连接状态") {
                    LabeledContent("回环 VPN（LocalDevVPN）") {
                        Text(vpnConnected ? "已连接" : "未连接")
                            .foregroundStyle(vpnConnected ? .green : .red)
                    }
                    LabeledContent("设备配对") {
                        Text(pairing.isPaired ? "已配对" : "未配对")
                            .foregroundStyle(pairing.isPaired ? .green : .red)
                    }
                }

                Section("第一步 · 配对") {
                    if pairing.isPaired {
                        Text("已经配对好了，这一步不用再做。")
                    } else {
                        Text("先在电脑上打开配套工具生成配对文件，再把配对文件导入本应用。配对是一次性的，配好以后每次打开就能直接连。")
                        Text("还没配对也没关系：下面的设置先按手动方式走，配好对以后再回来点一次就行。")
                    }
                }

                // 1.0.3(2): the automatic path is gone with the
                // Assistive Dot page (Grace, 2026-12-10) — setup
                // is manual for everyone now, paired or not.
                Section("手动设置") {
                    Text("1. 打开 LocalDevVPN 并连接。")
                    Text("2. 系统设置 → 辅助功能 → 触控 → 辅助触控：打开小圆点。")
                    Text("3. 在「快捷指令」App 里建好三个快捷指令，再回辅助触控里把单点、轻点两下、长按分别绑上。")
                }

                Section {
                    Button {
                        onFinish()
                    } label: {
                        Text("开始使用")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .navigationTitle("教程设置")
        }
    }
}
