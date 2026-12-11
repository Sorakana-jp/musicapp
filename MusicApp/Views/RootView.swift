import SwiftUI

struct RootView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        TabView {
            ForEach([AppTab.separation, .practice, .analysis], id: \.self) { tab in
                FeatureHomeView(tab: tab)
                    .tabItem { Label(tab.title, systemImage: tab.icon) }
            }
        }
        .alert("エラー", isPresented: Binding(
            get: { model.errorMessage != nil },
            set: { if !$0 { model.errorMessage = nil } }
        )) {
            Button("コピー") { UIPasteboard.general.string = model.errorMessage }
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorMessage ?? "")
        }
    }
}
