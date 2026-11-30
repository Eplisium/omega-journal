import SwiftUI
import OmegaJournalCore

extension EntryListView {
    // MARK: Search bar

    var searchBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(OmegaTheme.font(.meta))
                    .foregroundColor(theme.secondaryTextColor)
                TextField("Search entries…", text: $vm.searchText)
                    .textFieldStyle(.plain)
                    .font(OmegaTheme.font(.caption))
                    .foregroundColor(theme.titleTextColor)
                    .focused($searchFocused)
                    .onChange(of: vm.searchText) { _, _ in vm.searchTextChanged() }
                if !vm.searchText.isEmpty {
                    Button {
                        clearSearch()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(OmegaTheme.font(.meta))
                            .foregroundColor(theme.secondaryTextColor)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, GlassSupport.usesGlass(.toolbarControl) ? 11 : 9)
            .padding(.vertical, GlassSupport.usesGlass(.toolbarControl) ? 7 : 6)
            // macOS 26: a glass search capsule like the system search field.
            .ojGlass(.toolbarControl, in: Capsule()) { field in
                field.background(
                    RoundedRectangle(cornerRadius: OmegaTheme.Radius.control, style: .continuous)
                        .fill(theme.cardColor.opacity(0.7))
                )
            }
            .overlay(
                RoundedRectangle(cornerRadius: GlassSupport.usesGlass(.toolbarControl) ? 100 : 7, style: .continuous)
                    .strokeBorder(searchFocused ? theme.accentColor.opacity(0.5) : .clear, lineWidth: 1)
            )

            // One row of equal-weight controls (same font, colour, height and
            // shape; accent only marks an ACTIVE state). Labels show when the
            // column is wide enough, icons-only otherwise — every control keeps
            // an accessibility label and a tooltip either way. The entry count
            // lives once, in the header badge.
            HStack(spacing: 0) {
                ViewThatFits(in: .horizontal) {
                    listControls(labeled: true)
                    listControls(labeled: false)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, OmegaTheme.Spacing.m)
        .padding(.top, OmegaTheme.Spacing.ms)
        .padding(.bottom, OmegaTheme.Spacing.s)
    }

    // MARK: List controls

    @ViewBuilder
    func listControls(labeled: Bool) -> some View {
        let density = ListDensity(rawValue: densityRaw) ?? .comfortable
        HStack(spacing: OmegaTheme.Spacing.xxs) {
            Menu {
                Picker("Density", selection: $densityRaw) {
                    ForEach(ListDensity.allCases) { d in Label(d.label, systemImage: d.icon).tag(d.rawValue) }
                }
                .pickerStyle(.inline)
            } label: {
                W2BrowseToolbarLabel(icon: density.icon, title: density.label, labeled: labeled)
            }
            .w2BrowsePlainMenu()
            .omegaTooltip("List density: \(density.label)")
            .accessibilityLabel("List density")
            .accessibilityValue(density.label)

            Button {
                withAnimation(reduceMotion ? nil : .default) { showFilters.toggle() }
            } label: {
                W2BrowseToolbarLabel(icon: "line.3.horizontal.decrease.circle\(vm.filter.isActive ? ".fill" : "")",
                                     title: vm.filter.activeCount > 0 ? "Filters \(vm.filter.activeCount)" : "Filters",
                                     labeled: labeled, isActive: vm.filter.isActive || showFilters)
            }
            .buttonStyle(.plain)
            .omegaTooltip(showFilters ? "Hide filters" : "Show filters")
            .accessibilityLabel(vm.filter.isActive ? "Filters, \(vm.filter.activeCount) active" : "Filters")

            sortMenu(labeled: labeled)

            Button {
                withAnimation(reduceMotion ? nil : .default) {
                    vm.isBulkSelecting.toggle()
                    if !vm.isBulkSelecting { vm.clearBulkSelection() }
                }
            } label: {
                W2BrowseToolbarLabel(icon: vm.isBulkSelecting ? "checkmark.circle.fill" : "checkmark.circle",
                                     title: "Select", labeled: labeled, isActive: vm.isBulkSelecting)
            }
            .buttonStyle(.plain)
            .omegaTooltip(vm.isBulkSelecting ? "Done selecting" : "Select multiple entries")
            .accessibilityLabel("Select multiple entries")
            .accessibilityAddTraits(vm.isBulkSelecting ? [.isSelected] : [])

            if !vm.searchText.trimmingCharacters(in: .whitespaces).isEmpty || vm.filter.isActive {
                Button {
                    savedSearchName = vm.searchText.trimmingCharacters(in: .whitespaces)
                    showSaveSearch = true
                    vm.recordRecentSearch(vm.searchText)
                } label: {
                    W2BrowseToolbarLabel(icon: "bookmark", title: "Save", labeled: labeled)
                }
                .buttonStyle(.plain)
                .omegaTooltip("Save this search as a smart folder")
                .accessibilityLabel("Save this search")
            }

            if biometricAuth.isAuthenticated && vm.hiddenCount > 0 {
                Button {
                    vm.lockHiddenEntries()
                } label: {
                    W2BrowseToolbarLabel(icon: "lock.fill", title: "Lock", labeled: labeled)
                }
                .buttonStyle(.plain)
                .omegaTooltip("Lock hidden entries (⌘L)")
                .accessibilityLabel("Lock hidden entries")
            }
        }
        .fixedSize()
    }

    /// Every sort the app supports in one menu, drawn like its neighbours.
    func sortMenu(labeled: Bool) -> some View {
        Menu {
            Picker("Sort by", selection: Binding(get: { vm.sortOrder }, set: { vm.setSortOrder($0) })) {
                ForEach(SortOrder.allCases) { order in
                    Label(order.rawValue, systemImage: order.icon).tag(order)
                }
            }
            .pickerStyle(.inline)
        } label: {
            W2BrowseToolbarLabel(icon: "arrow.up.arrow.down", title: vm.sortOrder.shortLabel, labeled: labeled)
        }
        .w2BrowsePlainMenu()
        .omegaTooltip("Sort: \(vm.sortOrder.rawValue)")
        .accessibilityLabel("Sort entries")
        .accessibilityValue(vm.sortOrder.rawValue)
    }

    /// Removable chips for every active filter, so constraints are never
    /// invisible once the filter panel is closed.
    @ViewBuilder
    var activeFilterChips: some View {
        let chips = vm.filter.chips
        if !chips.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(chips) { chip in
                        Button {
                            vm.filter = vm.filter.removing(chip.facet)
                        } label: {
                            HStack(spacing: 4) {
                                Text(chip.label).lineLimit(1)
                                Image(systemName: "xmark").font(OmegaTheme.font(.meta, .bold))
                            }
                            .font(OmegaTheme.font(.meta, .medium))
                            .foregroundColor(theme.accentColor)
                            .padding(.horizontal, OmegaTheme.Spacing.s)
                            .padding(.vertical, OmegaTheme.Spacing.xs)
                            .background(Capsule().fill(theme.accentColor.opacity(0.16)))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove filter \(chip.label)")
                    }
                    // One control clears everything narrowing the list —
                    // search text included — so nothing stays silently applied.
                    Button("Clear all") { perform(isSearchingCurrentCollection ? .clearAll : .clearFilters) }
                        .buttonStyle(.plain)
                        .font(OmegaTheme.font(.meta, .medium))
                        .foregroundColor(theme.secondaryTextColor)
                        .accessibilityLabel(ShellListConstraints.clearAllLabel(
                            hasSearch: isSearchingCurrentCollection, filterCount: vm.filter.activeCount))
                }
                .padding(.horizontal, OmegaTheme.Spacing.m)
            }
            .padding(.bottom, OmegaTheme.Spacing.sm)
        }
    }

    // MARK: Bulk action bar

    var bulkActionBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Text("\(vm.bulkSelection.count) selected")
                    .font(OmegaTheme.font(.meta, .medium))
                    .foregroundColor(theme.titleTextColor)

                Button("All") {
                    vm.bulkSelection = Set(displayed.map(\.id))
                }
                .buttonStyle(.plain)
                .font(OmegaTheme.font(.meta))
                .foregroundColor(theme.accentColor)

                Button("None") { vm.bulkSelection.removeAll() }
                    .buttonStyle(.plain)
                    .font(OmegaTheme.font(.meta))
                    .foregroundColor(theme.secondaryTextColor)
                    .keyboardShortcut(.escape, modifiers: [])

                if bulkStorage == .library && vm.journals.count > 1 {
                    Menu {
                        ForEach(vm.journals) { j in
                            Button(j.name) { vm.moveSelectedToJournal(j.id) }
                        }
                    } label: {
                        Label("Move", systemImage: "book.closed").font(OmegaTheme.font(.meta))
                    }
                    .menuStyle(.borderlessButton).fixedSize()
                    .disabled(vm.bulkSelection.isEmpty)
                    .accessibilityLabel("Move selected entries to a notebook")
                }

                Spacer()

                ForEach(bulkActions, id: \.self) { action in
                    bulkActionButton(action)
                }
                // A reading copy of just the selection (Trash never goes into a book).
                if bulkStorage != .trash {
                    bulkButton("book", "Export as Book (EPUB)") {
                        ExportManager.exportEPUB(vm: vm, scope: .selection(vm.bulkSelection))
                    }
                }
            }

            if showBulkTagField {
                HStack(spacing: 6) {
                    TextField("Tag name…", text: $bulkTagText)
                        .textFieldStyle(.plain)
                        .font(OmegaTheme.font(.meta))
                        .foregroundColor(theme.titleTextColor)
                        .onSubmit {
                            vm.bulkAddTag(bulkTagText)
                            bulkTagText = ""
                            showBulkTagField = false
                        }
                    Button("Add") {
                        vm.bulkAddTag(bulkTagText)
                        bulkTagText = ""
                        showBulkTagField = false
                    }
                    .buttonStyle(.plain)
                    .font(OmegaTheme.font(.meta, .medium))
                    .foregroundColor(theme.accentColor)
                }
                .padding(.horizontal, OmegaTheme.Spacing.s)
                .padding(.vertical, OmegaTheme.Spacing.sm)
                .background(RoundedRectangle(cornerRadius: OmegaTheme.Radius.chip).fill(theme.backgroundColor.opacity(0.6)))
            }
        }
        .padding(.horizontal, OmegaTheme.Spacing.m)
        .padding(.vertical, OmegaTheme.Spacing.s)
        .background(theme.accentColor.opacity(0.1))
    }

    @ViewBuilder
    func bulkActionButton(_ action: BulkEntryAction) -> some View {
        switch action {
        case .favorite:
            bulkButton("star", "Favorite") { vm.bulkFavorite() }
        case .tag:
            bulkButton("number", "Tag") { withAnimation(reduceMotion ? nil : .default) { showBulkTagField.toggle() } }
        case .archive:
            bulkButton("archivebox", "Archive") { vm.bulkArchive() }
        case .unarchive:
            bulkButton("tray.and.arrow.up", "Unarchive") { vm.bulkUnarchive() }
        case .moveToTrash:
            bulkButton("trash", "Move to Trash", destructive: true) { vm.bulkMoveToTrash() }
        case .restoreFromTrash:
            bulkButton("arrow.uturn.backward", "Restore") { vm.bulkRestoreFromTrash() }
        case .deleteForever:
            bulkButton("trash.slash", "Delete Forever", destructive: true) {
                showBulkPermanentDeleteConfirmation = true
            }
        }
    }

    func bulkButton(_ icon: String, _ help: String, destructive: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(OmegaTheme.font(.meta))
                .foregroundColor(destructive ? theme.dangerColor : theme.accentColor)
                .frame(width: OmegaTheme.scaled(22), height: OmegaTheme.scaled(22))
        }
        .buttonStyle(.plain)
        .disabled(vm.bulkSelection.isEmpty)
        .opacity(vm.bulkSelection.isEmpty ? 0.4 : 1)
        .omegaTooltip(help, accent: destructive ? theme.dangerColor : nil)
        .accessibilityLabel(help)
    }

    var trashBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle").font(OmegaTheme.font(.meta))
            Text("Entries are deleted forever after \(DatabaseManager.trashRetentionDays) days.")
                .font(OmegaTheme.font(.meta))
            Spacer()
            Button("Empty Trash") { showEmptyTrashConfirmation = true }
                .buttonStyle(.plain)
                .font(OmegaTheme.font(.meta, .semibold))
                .foregroundColor(theme.dangerColor)
        }
        .foregroundColor(theme.secondaryTextColor)
        .padding(.horizontal, OmegaTheme.Spacing.m)
        .padding(.vertical, OmegaTheme.Spacing.s)
        .background(theme.dangerColor.opacity(0.08))
    }
}
