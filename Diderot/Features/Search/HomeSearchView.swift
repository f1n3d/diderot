import SwiftUI

/// Search tab: the home screen with a search field at the top.
struct HomeSearchView: View {
    @Environment(AppSession.self) private var session
    #if DEBUG
    @State private var search = SearchModel(query: DebugLaunch.query ?? "")
    #else
    @State private var search = SearchModel()
    #endif
    @State private var isSearching = false

    var body: some View {
        @Bindable var search = search
        HomeView(search: search)
            .searchable(text: $search.query, isPresented: $isSearching, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: Text("Search pages"))
            .autocorrectionDisabled()
            // Opened empty, the field takes the keyboard at once; back from a result, the results show without it.
            .onAppear { if search.query.isEmpty { isSearching = true } }
            .task(id: search.key) {
                search.session = session
                await search.run()
            }
    }
}
