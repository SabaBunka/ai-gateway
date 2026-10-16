import GatewayProtocol
import SwiftUI

struct GatewayModelPicker: View {
  let models: [GatewayModel]
  @Binding var selection: String
  @State private var search = ""
  @FocusState private var searchFocused: Bool

  private var selectionLabel: String {
    models.first { $0.id == selection }?.name ?? "公開モデルから自動選択"
  }

  private var matchingModels: [GatewayModel] {
    let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
    return models.filter {
      query.isEmpty || $0.name.localizedCaseInsensitiveContains(query)
        || $0.id.localizedCaseInsensitiveContains(query)
    }.sorted {
      let order = $0.name.localizedStandardCompare($1.name)
      return order == .orderedSame
        ? $0.id.localizedStandardCompare($1.id) == .orderedAscending
        : order == .orderedAscending
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack {
        Text("既定モデル")
        HStack(spacing: 4) {
          TextField(
            "モデルを検索して選択",
            text: Binding(
              get: { searchFocused ? search : selectionLabel },
              set: { search = $0 })
          )
          .autocorrectionDisabled()
          .textFieldStyle(.plain)
          .focused($searchFocused)
          .onExitCommand { searchFocused = false }
          .accessibilityLabel("既定モデルを検索して選択")
          Button {
            searchFocused.toggle()
          } label: {
            Image(systemName: "chevron.down")
              .foregroundStyle(.secondary)
          }
          .buttonStyle(.plain)
          .focusable(false)
          .accessibilityLabel(searchFocused ? "モデル一覧を閉じる" : "モデル一覧を開く")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(.background, in: RoundedRectangle(cornerRadius: 6))
        .overlay {
          RoundedRectangle(cornerRadius: 6)
            .strokeBorder(
              searchFocused ? Color.accentColor : Color.secondary.opacity(0.3),
              lineWidth: searchFocused ? 2 : 1)
        }
      }
      if searchFocused {
        VStack(alignment: .leading, spacing: 0) {
          modelButton(id: "", name: "公開モデルから自動選択")
          Divider()
          if matchingModels.isEmpty {
            Text("一致するモデルはありません")
              .foregroundStyle(.secondary)
              .padding(8)
          } else {
            ScrollView {
              LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(matchingModels) { entry in
                  modelButton(id: entry.id, name: entry.name)
                }
              }
            }
            .frame(height: min(CGFloat(matchingModels.count) * 28, 196))
          }
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
      }
    }
    .onChange(of: searchFocused) { _, _ in search = "" }
  }

  private func modelButton(id: String, name: String) -> some View {
    Button {
      selection = id
      searchFocused = false
    } label: {
      HStack {
        Text(name)
        if !id.isEmpty, name != id {
          Text(id).foregroundStyle(.secondary)
        }
        Spacer()
        if id == selection {
          Image(systemName: "checkmark")
        }
      }
      .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
      .padding(.horizontal, 8)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .focusable(false)
  }
}
