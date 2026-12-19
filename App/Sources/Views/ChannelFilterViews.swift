import MumbleCore
import SwiftUI

/// Toolbar button next to the one that hides the sidebar: filters for the channel list.
struct ChannelFilterButton: View {
    let connection: ConnectionModel
    @State private var isShown = false

    var body: some View {
        let isActive = connection.treeFilter.isActive
        Button {
            isShown.toggle()
        } label: {
            Label("Filter", systemImage: isActive ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
        .help(isActive ? "Channel list filtered" : "Filter the channel list")
        .popover(isPresented: $isShown, arrowEdge: .bottom) {
            ChannelFilterPanel(list: connection.channelList, isActive: isActive)
        }
    }
}

private struct ChannelFilterPanel: View {
    @Bindable var list: ChannelListState
    let isActive: Bool
    @FocusState private var searchFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Show").font(.headline)
            TextField("Users or channels", text: $list.search, prompt: Text("Find users or channels"))
                .textFieldStyle(.roundedBorder)
                .focused($searchFocused)
            Toggle("Only my channel", isOn: $list.onlyMyChannel)
            Toggle("Hide empty channels", isOn: $list.hidesEmptyChannels)
            Toggle("Only friends", isOn: $list.onlyFriends)
                .help("People you marked as friends (right-click a user)")
            HStack {
                Spacer()
                Button("Show All") { list.clearFilters() }
                    .disabled(!isActive)
            }
        }
        .toggleStyle(.checkbox)
        .padding(16)
        .frame(width: 260)
        .onAppear { searchFocused = true }
    }
}

/// Toolbar button with a crosshair: scrolls the channel list to you.
struct FindMeButton: View {
    let connection: ConnectionModel

    var body: some View {
        Button {
            if let own = connection.model.ownSession { connection.channelList.reveal(own) }
        } label: {
            Label("Show Me", systemImage: "scope")
        }
        .help("Show me in the channel list")
        .disabled(connection.model.ownSession == nil)
    }
}

/// Top of a filtered channel list: says so, with a way back to everything.
struct ChannelFilterBanner: View {
    let list: ChannelListState
    let isEmpty: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal.decrease.circle.fill").foregroundStyle(.tint)
                Text("Filtered").fontWeight(.medium)
                Spacer()
                Button("Show All") { list.clearFilters() }
                    .buttonStyle(.borderless)
            }
            if isEmpty {
                Text("Nobody and nothing matches.").foregroundStyle(.secondary)
            }
        }
        .font(.callout)
    }
}
