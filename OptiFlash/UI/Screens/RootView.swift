import SwiftUI

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            IvoryBackground()
            VStack(spacing: 10) {
                HeaderView(unitID: settings.unitID)
                ZStack {
                    switch model.tab {
                    case .operate: OperateView().transition(tabTransition)
                    case .archive: ArchiveView().transition(tabTransition)
                    case .logs: LogsView().transition(tabTransition)
                    case .settings: SettingsView().transition(tabTransition)
                    }
                }
                .frame(maxHeight: .infinity, alignment: .top)
                .animation(reduceMotion ? nil : Motion.content, value: model.tab)
                TabBarView(selection: model.tab) { model.requestTab($0) }
            }
            .padding(.horizontal, 12)
            .padding(.top, 2)
            if model.pendingMode != nil || model.pendingTab != nil {
                ConfirmPanel(title: "Stop the running optical session?",
                             message: "Switching now stops the torch/camera session first. Its partial data is still saved. Nothing restarts automatically.",
                             confirmTitle: "Stop and switch",
                             onConfirm: { model.confirmPendingNavigation() },
                             onCancel: { model.cancelPendingNavigation() })
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: model.pendingMode != nil || model.pendingTab != nil)
        .sheet(item: $model.shareItem) { item in
            ShareSheet(urls: item.urls).presentationDetents([.medium, .large])
        }
        .onAppear { model.refreshCamera() }
    }

    private var tabTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8))
    }
}

struct OperateView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                DialPanel(mode: model.mode) { model.requestMode($0) }
                ZStack {
                    switch model.mode {
                    case .tx: TXView().transition(.opacity)
                    case .test: TestView().transition(.opacity)
                    case .rx: RXView().transition(.opacity)
                    }
                }
                .animation(reduceMotion ? nil : Motion.content, value: model.mode)
            }
            .padding(.bottom, 12)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.interactively)
    }
}
