import GatewayProtocol
import SwiftUI

struct GatewayModelPicker: View {
  let models: [GatewayModel]
  @Binding var selection: String
  @State private var search = ""
  @FocusState private var searchFocused: Bool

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
      TextField("モデルを検索", text: $search)
        .autocorrectionDisabled()
        .textFieldStyle(.roundedBorder)
        .focused($searchFocused)
        .onExitCommand { searchFocused = false }
      if searchFocused {
        if matchingModels.isEmpty {
          Text("一致するモデルはありません")
            .foregroundStyle(.secondary)
        } else {
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
              ForEach(matchingModels) { entry in
                Button {
                  selection = entry.id
                  search = ""
                  searchFocused = false
                } label: {
                  HStack {
                    Text(entry.name)
                    if entry.name != entry.id {
                      Text(entry.id).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if entry.id == selection {
                      Image(systemName: "checkmark")
                    }
                  }
                  .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                  .padding(.horizontal, 8)
                  .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
              }
            }
          }
          .frame(height: min(CGFloat(matchingModels.count) * 28, 196))
          .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
          .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.quaternary))
        }
      }
    }
    if !searchFocused {
      Picker("既定モデル", selection: $selection) {
        Text("Providerの既定値").tag("")
        ForEach(matchingModels) { entry in Text(entry.name).tag(entry.id) }
        if !selection.isEmpty, !matchingModels.contains(where: { $0.id == selection }) {
          Text(models.first(where: { $0.id == selection })?.name ?? selection).tag(selection)
        }
      }
    }
  }
}
