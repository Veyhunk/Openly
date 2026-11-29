import SwiftUI

struct HomeView: View {
    @Bindable var store: AppStore
    @NativeState private var takeoverEnabled = OpenlyPreferences.takeoverEnabled

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("欢迎使用 Openly").font(.title)
                    Text("Openly 接收文件和链接，在打开前让你选择应用、浏览器个人资料、窗口或标签组。")
                        .font(.callout).foregroundStyle(.secondary)
                }
                GroupBox("打开接管") {
                    Toggle("启用打开接管", isOn: $takeoverEnabled)
                        .onChange(of: takeoverEnabled) { OpenlyPreferences.takeoverEnabled = takeoverEnabled }
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                GroupBox("常用入口") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("文件类型、应用和打开接管分别管理默认打开方式与每次打开时的选择。")
                        HStack {
                            Button("打开接管") { store.page = "打开接管" }
                            Button("权限设置") { store.page = "权限设置" }
                            Button("偏好设置") { store.page = "偏好设置" }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(24)
            .frame(maxWidth: 820, alignment: .leading)
        }
        .navigationTitle("首页")
    }
}
