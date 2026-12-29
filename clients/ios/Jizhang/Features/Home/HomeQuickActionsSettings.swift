import SwiftUI

struct HomeQuickActionsSettings: View {
    @Binding var selection: [HomeQuickAction]
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        List {
            Section {
                ForEach(selection) { action in Label(action.title, systemImage: action.symbol) }
                    .onMove { selection.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { selection.remove(atOffsets: $0) }
            } header: { Text("已选入口") } footer: {
                Text("最多四项。拖动调整顺序，删除可隐藏入口。核心页面仍可从底栏、首页总览或「我的」打开。")
            }.jizhangThemedRow()
            Section("添加入口") {
                ForEach(HomeQuickAction.allCases.filter { !selection.contains($0) }) { action in
                    Button { selection.append(action) } label: { Label(action.title, systemImage: action.symbol) }
                        .disabled(selection.count >= 4)
                }
            }.jizhangThemedRow()
            Section { Button("恢复默认") { selection = HomeQuickAction.defaults } }.jizhangThemedRow()
        }
        .environment(\.editMode, .constant(.active))
        .jizhangThemedList()
        .navigationTitle("首页快捷入口")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
    }
}
