import Foundation

/// The outcome of reconciling a catalogue with a scan.
public struct SettingsCatalogRefresh: Sendable {
    /// The reconciled catalogue.
    public let catalog: SettingsPaneCatalog
    /// `id`s dropped because the scan shows the pane or anchor is not on this Mac.
    public let removed: [String]
    /// `id`s of panes added because the scan found them and the table lacked them.
    public let added: [String]
    /// `id`s kept although their pane was not in the scan, because the scan
    /// was incomplete or found too little to be believed. Empty after a
    /// healthy scan.
    public let unconfirmed: [String]
    /// Identifiers of scanned panes not added because the scan found no
    /// usable English name for them.
    public let unnamed: [String]
}

extension SettingsPaneCatalog {
    /// Reconciles this catalogue with what a scanner found. Removal needs
    /// positive evidence; a failed read never removes anything.
    ///
    /// - A destination is dropped when the scan read its pane and the pane
    ///   does not allow the URL scheme, when its anchor is missing from a
    ///   pane whose search terms were read, or when its scene is not declared.
    /// - A destination whose pane is absent from the scan is dropped only if
    ///   the scan is complete (`SettingsScanResult.isComplete`: no unreadable
    ///   folder, Info.plist or extension list) and found at least half of
    ///   the panes this catalogue lists. Otherwise it is kept and listed in
    ///   `unconfirmed`.
    /// - A scanned pane with no pane row here is added: the curated row of
    ///   the bundled table if there is one, else a row under the scanned name
    ///   with provenance `.scannedExtension`. Panes in
    ///   `hiddenPaneIdentifiers`, panes that do not allow the URL scheme and
    ///   panes with no usable name (listed in `unnamed`) are not added.
    /// - Curated titles, keywords and symbols are never overwritten.
    /// - A scan that found no settings extension at all changes nothing.
    ///
    /// Cost: linear in catalogue plus scan; rebuilds the search index. Not for
    /// the keystroke path.
    public func refreshed(with scan: SettingsScanResult) -> SettingsCatalogRefresh {
        guard !scan.extensions.isEmpty else {
            return SettingsCatalogRefresh(catalog: self, removed: [], added: [], unconfirmed: [], unnamed: [])
        }
        var byIdentifier: [String: ScannedSettingsExtension] = [:]
        for scanned in scan.extensions where byIdentifier[scanned.identifier] == nil {
            byIdentifier[scanned.identifier] = scanned
        }

        // A pane absent from the scan is removed only when the scan read
        // everything it looked at and found most of what the catalogue lists.
        // Otherwise absence is a failed read, not an uninstalled pane.
        let listedPanes = Set(destinations.map(\.paneIdentifier))
        let foundPanes = listedPanes.filter { byIdentifier[$0] != nil }.count
        let absenceIsEvidence = scan.isComplete && foundPanes * 2 >= listedPanes.count

        var kept: [SettingsDestination] = []
        var removed: [String] = []
        var unconfirmed: [String] = []
        var knownPanes: Set<String> = []
        for destination in destinations {
            if let scanned = byIdentifier[destination.paneIdentifier] {
                guard scanned.allowsURLScheme else {
                    removed.append(destination.id)
                    continue
                }
                if let anchor = destination.anchor {
                    let present: Bool
                    switch destination.provenance {
                    case .sidebarScene:
                        present = scanned.scenes.contains(anchor)
                    default:
                        // No search terms read for the pane: no evidence either way, keep.
                        present = scanned.anchors.isEmpty || scanned.anchors.contains { $0.key == anchor }
                    }
                    guard present else {
                        removed.append(destination.id)
                        continue
                    }
                }
            } else if absenceIsEvidence {
                removed.append(destination.id)
                continue
            } else {
                unconfirmed.append(destination.id)
            }
            if destination.kind == .pane { knownPanes.insert(destination.paneIdentifier) }
            kept.append(destination)
        }

        var hostedIn: [String: ScannedSettingsExtension] = [:]
        for scanned in scan.extensions {
            for hosted in scanned.hostedIdentifiers where hostedIn[hosted] == nil { hostedIn[hosted] = scanned }
        }
        var added: [String] = []
        var unnamed: [String] = []
        for scanned in scan.extensions
        where scanned.allowsURLScheme
            && !knownPanes.contains(scanned.identifier)
            && !Self.hiddenPaneIdentifiers.contains(scanned.identifier) {
            // A catalogue the caller filtered gets the curated row back.
            if let curated = Self.bundled.destination(id: scanned.identifier), destination(id: curated.id) == nil {
                kept.append(curated)
                added.append(curated.id)
                knownPanes.insert(scanned.identifier)
                continue
            }
            // An unlocalised Info.plist name ("PowerPreferences") is not a title.
            let title = scanned.alternateNames.first ?? (scanned.displayNameIsLocalized ? scanned.displayName : "")
            guard !title.isEmpty else {
                unnamed.append(scanned.identifier)
                continue
            }
            var subtitle = SettingsDestination.rootSubtitle
            if let host = hostedIn[scanned.identifier] {
                let hostTitle = kept.first { $0.kind == .pane && $0.paneIdentifier == host.identifier }?.title
                    ?? host.displayName
                if !hostTitle.isEmpty { subtitle += " › " + hostTitle }
            }
            var keywords = scanned.alternateNames
            if scanned.displayName != title, !scanned.displayName.isEmpty { keywords.append(scanned.displayName) }
            keywords.removeAll { $0 == title }
            guard let destination = SettingsDestination(
                paneIdentifier: scanned.identifier, title: title, subtitle: subtitle, keywords: keywords,
                graphicIconType: scanned.graphicIconType ?? scanned.sidebarIconTypes.first,
                legacyPaneIdentifier: scanned.legacyIdentifiers.first,
                provenance: .scannedExtension)
            else { continue }
            kept.append(destination)
            added.append(destination.id)
            knownPanes.insert(scanned.identifier)
        }
        return SettingsCatalogRefresh(
            catalog: SettingsPaneCatalog(destinations: kept), removed: removed, added: added,
            unconfirmed: unconfirmed, unnamed: unnamed)
    }
}
