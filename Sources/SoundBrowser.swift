import SwiftUI
import UniformTypeIdentifiers

struct SoundBrowser: View {
    @EnvironmentObject private var store:PerformanceStore
    @Environment(\.dismiss) private var dismiss
    let index:Int
    @State private var collection="All Sounds"
    @State private var query=LibraryQuery()
    @AppStorage("library.filterColumns") private var savedFacets="Note Range|Type|Timbre|Articulation"
    /// The chosen order is a view preference like the facet columns. The Random seed
    /// travels with it so a relaunch reproduces the list the performer was reading.
    @AppStorage("library.order") private var savedOrder=LibrarySort.name.rawValue
    @AppStorage("library.shuffleSeed") private var savedSeed=""
    @AppStorage("library.ascending") private var savedAscending=""
    @State private var facets:[LibraryFacet]=[.noteRange,.type,.timbre,.articulation]
    @State private var selectedID:String?
    @State private var importHub=false
    @State private var showingImportNotes=false
    @State private var locating=false
    @State private var locateTarget:String?
    @State private var locatingSamples=false
    @State private var samplesTarget:String?
    /// Result of the last library edit. The sheet is modal, so the store's own
    /// message would otherwise be shown behind it.
    @State private var removalFeedback=LibraryRemovalFeedback()
    /// A repair result from `store.message`, shown here because this modal does not
    /// otherwise display the store's message and must not consume removal feedback.
    @State private var repairNotice:String?
    /// The entry the last successful removal reported, so its notice can offer Undo.
    @State private var auditionToken:UUID?
    @State private var instruments=ExternalInstrumentRack.instruments()
    private var targetLayer:Layer {store.patch.layers[index]}
    private var isReplacing:Bool {targetLayer.loaded}
    private var destinationTitle:String {isReplacing ? "Replace Sound in Module \(index+1)":"Add Sound to Module \(index+1)"}
    private var primaryActionTitle:String {isReplacing ? "Replace Sound":"Add Sound"}
    /// Shared with Settings so a setup change reaches the library immediately.
    private var destinations:[ExternalMIDIDestination] { store.midiDestinations }
    private var collections:[String] {
        let standard=["All Sounds","My Sounds","Audio Units","External MIDI"]
        return standard + Set(store.librarySounds.map(\.collection).filter{$0 != "Tonic Pads"}).subtracting(standard).sorted{$0.localizedStandardCompare($1) == .orderedAscending}
    }
    private var sounds:[BrowserSound] {
        var result:[BrowserSound]=[]
        let entries=store.librarySounds
        let entryOrder=Dictionary(entries.enumerated().map{($0.element.id,$0.offset+1)},uniquingKeysWith:{first,_ in first})
        result += entries.map {entry in
            if collection == "MainStage Archive",entry.hostPath != nil,
               let converted=entries.first(where:{$0.sourceArchiveID == entry.id && ($0.sound != nil || $0.layer != nil)}) {
                return BrowserSound.archive(entry,converted:converted)
            }
            return BrowserSound.library(entry)
        }
        result += instruments.map { component in
            var item=BrowserSound(id:"au-\(component.id)",name:component.name,collection:"Audio Units",tags:.init(category:"Instruments",type:"Audio Unit",sourceModel:component.vendor ?? "Audio Unit"),external:ExternalSound(kind:.audioUnit,name:component.name,component:component))
            item.unavailableReason=component.unavailableReason
            item.validationNote=component.validated == false ? "Not validated by auval; it may still work." : nil
            return item
        }
        result += destinations.map{BrowserSound(id:"midi-\($0.id)",name:$0.name,collection:"External MIDI",tags:.init(category:"External MIDI",type:"MIDI Destination",sourceModel:"External MIDI"),destination:$0)}
        #if os(iOS)
        let mobile = true
        #else
        let mobile = false
        #endif
        return result.map { $0.checkingAudioUnitAvailability(installed: instruments, isMobile: mobile) }
            .map { $0.checkingContent(store.libraryContentIssues) }.filter {sound in
            guard sound.collection != "Tonic Pads" else{return false}
            switch collection {
            // A sound with missing content stays listed so Locate can repair it;
            // hiding it would leave no way back from a moved library.
            case "All Sounds":return (sound.playable || sound.isAudioUnit || sound.contentIssue != nil) && sound.destination == nil
            case "MainStage Archive":return entries.contains(where:{$0.id == sound.id && $0.hostPath != nil})
            case "Sunday Free":return sound.collection.hasPrefix("Sunday Free") && sound.playable
            case "Sunday App":return sound.collection.hasPrefix("Sunday App")
            // Keep unavailable Audio Units listed so the reason is visible; every
            // other collection also keeps saved AU entries visible for repair.
            case "Audio Units":return sound.collection == "Audio Units"
            default:return sound.collection == collection && (sound.playable || sound.isAudioUnit || sound.contentIssue != nil)
            }
        }.map {sound in
            var item=sound;item.rating=store.soundRatings[sound.ratingID] ?? 0
            item.favorite=store.soundFavorites[sound.ratingID] != nil
            item.addedOrder=entryOrder[sound.ratingID] ?? 0
            return item
        }
    }
    private let selectionColor=Color(red:0.49,green:0.61,blue:0.82)
    private var results:[BrowserSound] {query.results(sounds)}
    private var selection:BrowserSound? {results.first{$0.id == selectedID}}
    private var emptyState:LibraryEmptyState {
        LibraryEmptyState.resolve(catalogUnreadable:store.libraryRecoveryRequired,searching:!query.search.isEmpty,filtering:!query.filters.isEmpty || query.favoritesOnly)
    }
    private var browserFrame:some View {
        EditorFrame(title:"Library",width:960,height:650,showsHeader:false) {
            header
            // One recovery control at a time: with no result rows the empty state
            // carries the action, and the bar covers a catalog that still lists rows.
            if store.libraryRecoveryRequired && !results.isEmpty {libraryErrorBar}
            filterBar
            if let notice=removalFeedback.text {libraryNoticeBar(notice,showsUndo:removalFeedback.removed != nil)}
            if let notice=repairNotice {libraryNoticeBar(notice,onDismiss:{repairNotice=nil})}
            GeometryReader {geometry in
                ScrollView(.horizontal) {
                    HStack(spacing:0) {
                        ForEach(Array(facets.enumerated()),id:\.offset) {offset,facet in
                            facetColumn(facet,offset:offset).frame(width:max(135,(geometry.size.width-315)/4))
                            Rectangle().fill(Color.black.opacity(0.25)).frame(width:1)
                        }
                        resultColumn.frame(width:310)
                    }.frame(minWidth:geometry.size.width)
                }
            }
            footer
        }
    }
    private var browserImports:some View {
        browserFrame.sheet(isPresented:$importHub){SoundImportView().environmentObject(store)}
        .fileImporter(isPresented:$locating,allowedContentTypes:[.data]) { result in
            defer {locateTarget=nil}
            guard case .success(let url)=result,let id=locateTarget else{return}
            store.relinkLibrarySound(id,from:url)
            if let message=store.message {repairNotice=message;store.message=nil}
        }
        .fileImporter(isPresented:$locatingSamples,allowedContentTypes:[.folder]) { result in
            defer {samplesTarget=nil}
            guard case .success(let url)=result,let id=samplesTarget else{return}
            store.relinkLibrarySamples(id,from:url)
            // The repair reports through `store.message`; carry it into the browser's
            // own notice so a rejected folder explains itself, without touching any
            // pending removal Undo.
            if let message=store.message {repairNotice=message;store.message=nil}
        }
    }
    private func restoreBrowserPreferences() {
        store.refreshLibraryContent()
        query=LibraryQuery(storedOrder:savedOrder,storedSeed:UInt64(savedSeed),storedAscending:Bool(savedAscending))
        let restored=savedFacets.split(separator:"|").compactMap{LibraryFacet(rawValue:String($0))}
        if restored.count==4 && Set(restored).count==4 {facets=restored}
    }
    private var browserAppearance:some View {
        browserImports.onAppear(perform:restoreBrowserPreferences)
    }
    private var browserPreferences:some View {
        browserAppearance
        .onChange(of:facets){(values:[LibraryFacet]) in savedFacets=values.map(\.rawValue).joined(separator:"|")}
        .onChange(of:query.ordering){(value:LibrarySort) in savedOrder=value.rawValue}
        .onChange(of:query.ascending){(value:Bool) in savedAscending=value ? "true":"false"}
        .onChange(of:query.shuffleSeed){(value:UInt64) in savedSeed=value == 0 ? "":String(value)}
    }
    var body:some View {
        browserPreferences.onDisappear {endPreview()}
        .onChange(of:selectedID){_ in previewRange();if auditionToken != nil {auditionSelection()}}
        .onChange(of:collection){_ in selectedID=nil;query.filters=[:];removalFeedback.dismiss()}
        .onChange(of:query.search){_ in clearHiddenSelection()}
        .onChange(of:query.filters){_ in clearHiddenSelection()}
        .onChange(of:store.librarySounds){_ in clearHiddenSelection();store.refreshLibraryContent()}
        // Unfavoriting can remove the selected row from Favorites results; the
        // selection observer then ends its audition and range preview.
        .onChange(of:store.soundFavorites){_ in clearHiddenSelection()}
    }
    private var header:some View {
        HStack(spacing:16) {
            Text("Library")
            LibraryChoiceMenu(title:collection,choices:collections,accessibility:"Sound collection: \(collection)"){collection=$0}.frame(width:235)
            Spacer(minLength:0)
            HStack(spacing:5){RoundedRectangle(cornerRadius:2).fill(StageTheme.colors[index % StageTheme.colors.count]).frame(width:15,height:15);Text(destinationTitle).font(StageTheme.font(15,weight:.bold)).accessibilityLabel(destinationTitle)}
            Spacer(minLength:0)
            HStack{Image(systemName:"magnifyingglass").foregroundStyle(.secondary);TextField("Search",text:$query.search).textFieldStyle(.plain).accessibilityLabel("Search sounds")}.padding(14).frame(width:250).background(StageTheme.panel,in:RoundedRectangle(cornerRadius:8))
            Button{importHub=true}label:{Image(systemName:"plus.circle").font(.title2)}.buttonStyle(.plain).accessibilityLabel("Import Sounds").help("Import sounds into My Sounds")
        }.padding(16).frame(height:78).background(StageTheme.base)
    }
    private func facetColumn(_ facet:LibraryFacet,offset:Int)->some View {
        let options=query.options(facet,in:sounds)
        return VStack(spacing:0) {
            LibraryChoiceMenu(title:facet.rawValue,choices:LibraryFacet.allCases.map(\.rawValue).sorted(),accessibility:"Filter column \(offset+1): \(facet.rawValue)"){name in
                guard let item=LibraryFacet(rawValue:name) else{return}
                if let other=facets.firstIndex(of:item),other != offset {facets[other]=facet} else if item != facet {query.filters[facet]=nil};facets[offset]=item;clearHiddenSelection()
            }.padding(8).frame(height:70)
            ScrollView {
                LazyVStack(alignment:.leading,spacing:2) {
                    ForEach(options,id:\.self){value in
                        Button{query.filters[facet]=value;clearHiddenSelection()}label:{Text(value).font(StageTheme.font(16)).fontWeight(.regular).multilineTextAlignment(.leading).frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,12).padding(.vertical,14).background((query.filters[facet] ?? "All") == value ? selectionColor : .clear,in:RoundedRectangle(cornerRadius:7)).foregroundStyle((query.filters[facet] ?? "All") == value ? .white : .white.opacity(0.85))}.buttonStyle(.plain).accessibilityLabel("\(facet.rawValue): \(value)")
                    }
                    if options.count<=1 {
                        Text("No \(facet.rawValue.lowercased()) values match the current search and filters.")
                            .font(StageTheme.font(12)).foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth:.infinity,alignment:.leading)
                            .padding(.horizontal,12).padding(.vertical,14)
                    }
                }.padding(.horizontal,8)
            }
        }.background(StageTheme.panel)
    }
    /// The catalog error state stays visible above the results, not only as a
    /// dismissed alert or in Settings, so recovery is reachable where the user
    /// noticed the problem.
    private var libraryErrorBar:some View {
        HStack(spacing:12) {
            Image(systemName:"exclamationmark.triangle.fill").foregroundStyle(Color.orange)
            Text("The saved sound catalog could not be read. Catalog writes are blocked and this list may be incomplete.")
                .font(StageTheme.font(12)).fixedSize(horizontal:false,vertical:true)
            Spacer(minLength:0)
            Button("Recover Previous Sound Catalog"){store.recoverPreviousLibrary()}
                .buttonStyle(StageButtonStyle())
                .accessibilityLabel("Recover the previous sound catalog")
                .help("Restore the last validated catalog. The damaged file is retained; samples and current patches are unchanged.")
        }.padding(.horizontal,16).frame(minHeight:46).background(StageTheme.raised.opacity(0.3))
        .accessibilityElement(children:.contain)
    }
    /// Removal keeps the managed file, so the outcome is stated here with its own
    /// dismiss control instead of disappearing into a modal-obscured message.
    private func libraryNoticeBar(_ text:String,showsUndo:Bool=false,onDismiss:(()->Void)?=nil)->some View {
        HStack(spacing:12) {
            Image(systemName:"checkmark.circle.fill").foregroundStyle(StageTheme.selected)
            Text(text).font(StageTheme.font(12)).fixedSize(horizontal:false,vertical:true)
            Spacer(minLength:0)
            if showsUndo {
                Button("Undo"){undoRemoval()}.buttonStyle(StageButtonStyle())
                    .accessibilityLabel("Undo the removal")
                    .help("Put the removed sound back in My Sounds with its tags and saved settings.")
            }
            Button("Dismiss"){if let onDismiss {onDismiss()} else {removalFeedback.dismiss()}}.buttonStyle(StageButtonStyle())
                .accessibilityLabel("Dismiss the library message")
        }.padding(.horizontal,16).frame(minHeight:46).background(StageTheme.raised.opacity(0.3))
        .accessibilityElement(children:.contain)
    }
    /// Undo needs no catalog recovery: removal keeps the managed file, so the
    /// removed entry is appended back and keeps its identity, tags and settings.
    private func undoRemoval() {
        guard let removed=removalFeedback.removed else{return}
        let restored=store.restoreLibrarySound(removed)
        removalFeedback.restoration(succeeded:restored,message:store.message ?? (restored ? "Restored \(removed.name).":"Could not restore \(removed.name)."))
        if restored {selectedID=removed.id}
        store.message=nil
    }
    /// Leaving the browser empties the search and filters but keeps the ordering,
    /// direction and Random seed: those observers persist the performer's saved
    /// preference, so a navigation action must not overwrite it.
    private func clearTransientQuery() {
        query.search=""
        query.filters=[:]
        query.favoritesOnly=false
        clearHiddenSelection()
    }
    private var filterBar:some View {
        ScrollView(.horizontal,showsIndicators:false) {
            HStack(spacing:8) {
                Text("Filters").font(StageTheme.font(11,weight:.semibold)).foregroundStyle(.secondary)
                ForEach(query.activeFilters) { filter in
                    Button {
                        query.filters[filter.facet]=nil
                        clearHiddenSelection()
                    } label: {
                        HStack(spacing:6) {
                            Text("\(filter.facet.rawValue): \(filter.value)").font(StageTheme.font(12))
                            Image(systemName:"xmark").font(.system(size:9,weight:.bold))
                        }.padding(.horizontal,10).padding(.vertical,7)
                         .background(StageTheme.raised.opacity(0.35),in:Capsule())
                         .overlay(Capsule().stroke(Color.white.opacity(0.10)))
                    }.buttonStyle(.plain)
                     .accessibilityLabel("Remove \(filter.facet.rawValue) filter: \(filter.value)")
                     .help("Remove this filter")
                }
                Button {query.favoritesOnly.toggle();clearHiddenSelection()} label: {
                    HStack(spacing:6) {
                        Image(systemName:query.favoritesOnly ? "star.fill":"star").font(.system(size:10,weight:.bold))
                        Text("Favorites").font(StageTheme.font(12))
                    }.padding(.horizontal,10).padding(.vertical,7)
                     .background(query.favoritesOnly ? selectionColor : StageTheme.raised.opacity(0.35),in:Capsule())
                     .overlay(Capsule().stroke(Color.white.opacity(0.10)))
                }.buttonStyle(.plain)
                 .accessibilityLabel(query.favoritesOnly ? "Show all sounds":"Show favorite sounds only")
                 .help("Show favorites only")
                if !query.activeFilters.isEmpty || query.favoritesOnly {
                    Button("Clear Filters") {query.filters=[:];query.favoritesOnly=false;clearHiddenSelection()}
                        .font(StageTheme.font(12,weight:.semibold)).buttonStyle(.plain)
                        .accessibilityLabel("Clear all library filters")
                }
            }.padding(.horizontal,16).frame(height:38)
        }.background(StageTheme.base)
    }
    private var favoriteTarget:CGFloat {
        #if os(iOS)
        return CGFloat(StageA11y.ratingStarTarget(touch:true))
        #else
        return CGFloat(StageA11y.ratingStarTarget(touch:false))
        #endif
    }
    private func soundNameButton(_ sound:BrowserSound)->some View {
        Button{selectedID=sound.id}label:{VStack(alignment:.leading,spacing:5){Text(sound.name).font(StageTheme.font(16)).multilineTextAlignment(.leading);if collection == "MainStage Archive" {Text(sound.playable ? "Playable":"Needs Conversion").font(StageTheme.font(11)).foregroundStyle(.secondary)};if sound.unavailableReason != nil || sound.contentIssue != nil {Text("Unavailable").font(StageTheme.font(11)).foregroundStyle(.orange)};if sound.collection == "Audio Units" {Text(sound.tags.sourceModel).font(StageTheme.font(11)).foregroundStyle(.secondary)}}.frame(maxWidth:.infinity,alignment:.leading).padding(.leading,14).padding(.vertical,13)}.buttonStyle(.plain).accessibilityLabel("\(sound.name), \((sound.unavailableReason != nil || sound.contentIssue != nil) ? "Unavailable" : sound.playable ? "Playable":"Needs Conversion")")
    }
    private func favoriteButton(_ sound:BrowserSound)->some View {
        Button{store.toggleFavorite(sound.ratingID)
            // A failed save leaves the favorite unchanged and says why in `store.message`,
            // which this modal does not otherwise show; keep any pending removal Undo.
            if let message=store.message {repairNotice=message;store.message=nil}
        }label:{Image(systemName:sound.favorite ? "star.fill":"star").font(.system(size:13,weight:.semibold)).frame(width:favoriteTarget,height:favoriteTarget).contentShape(Rectangle())}.buttonStyle(.plain).padding(.trailing,4)
                                .accessibilityLabel(sound.favorite ? "Remove \(sound.name) from favorites":"Add \(sound.name) to favorites")
                                .help(sound.favorite ? "Remove from favorites":"Add to favorites")
    }
    @ViewBuilder private func resultRow(_ sound:BrowserSound)->some View {
        #if os(iOS)
        VStack(alignment:.leading,spacing:0) {
            soundNameButton(sound)
            HStack(spacing:0) {
                favoriteButton(sound)
                SoundRatingControl(name:sound.name,rating:sound.rating){store.rateSound(sound.ratingID,$0)}.padding(.horizontal,12)
                Spacer(minLength:0)
            }
        }
        #else
        HStack(spacing:0) {
            soundNameButton(sound)
            favoriteButton(sound)
            SoundRatingControl(name:sound.name,rating:sound.rating){store.rateSound(sound.ratingID,$0)}.padding(.horizontal,12)
        }
        #endif
    }
    private var resultColumn:some View {
        VStack(spacing:0) {
            HStack(spacing:8) {
                Text("Order by").font(StageTheme.font(12))
                LibraryChoiceMenu(title:query.ordering.rawValue,choices:LibrarySort.allCases.map(\.rawValue),accessibility:"Order by \(query.ordering.rawValue)"){if let order=LibrarySort(rawValue:$0){query.order(by:order)}}
                Button{query.ascending.toggle()}label:{Image(systemName:query.ascending ? "arrow.down.to.line" : "arrow.up.to.line").frame(width: CGFloat(StageA11y.denseWidth(.librarySort)), height: CGFloat(StageA11y.denseHeight(.librarySort)))}.buttonStyle(.plain).accessibilityLabel(query.ascending ? "Sort descending" : "Sort ascending")
            }.padding(8).frame(height:70)
            ScrollView {
                LazyVStack(spacing:2) {
                    ForEach(results){sound in
                        resultRow(sound).background(selectedID == sound.id ? selectionColor:.clear,in:RoundedRectangle(cornerRadius:7)).foregroundStyle(selectedID == sound.id ? .white:.white.opacity(0.85))
                         .contextMenu {if let entry=sound.entry {
                            Button(sound.tags.recommended == true ? "Remove from Recommended":"Mark Recommended"){store.setSoundRecommended(entry.id,sound.tags.recommended != true)}
                            Menu("Note Range") {
                                ForEach(LibraryNoteRange.allCases,id:\.self) {range in
                                    Button {store.setSoundNoteRanges(entry.id,LibraryNoteRange.toggling(range,in:sound.tags.noteRanges))}label:{HStack{Text(range.rawValue);if sound.tags.noteRanges?.contains(range.rawValue)==true {Image(systemName:"checkmark")}}}
                                }
                                Divider();Button("Clear Note Range Tags"){store.setSoundNoteRanges(entry.id,[])}
                            }
                            Menu("Complexity"){ForEach(["Simple","Moderate","Complex"],id:\.self){value in Button(value){store.setSoundComplexity(entry.id,value)}};Divider();Button("Clear Complexity"){store.setSoundComplexity(entry.id,nil)}}
                            // Only user imports are removable here: bundled and
                            // optional-library entries are installed content, and the
                            // catalog should not offer to delete them by accident.
                            if entry.collection == "My Sounds" {
                                Divider()
                                Button(role:.destructive) {
                                    if let removed=store.removeLibrarySound(entry.id) {
                                        removalFeedback.removal(removed,message:store.message ?? "Removed \(removed.name) from My Sounds. Its file stays in the library folder so saved patches keep playing. Use Undo to restore it.")
                                    }
                                    else {removalFeedback.removal(nil,message:store.message ?? "Could not remove this sound.")}
                                    store.message=nil
                                    selectedID=nil
                                } label:{Label("Remove from My Sounds",systemImage:"trash")}
                            }
                        }}

                    }
                    if results.isEmpty {
                        VStack(spacing:14) {
                            Image(systemName:emptyState.offersRecovery ? "exclamationmark.triangle.fill":"tray.and.arrow.down").font(.system(size:38)).foregroundStyle(emptyState.offersRecovery ? Color.orange:StageTheme.selected)
                            Text(emptyState.title).font(StageTheme.font(17,weight:.semibold))
                            Text(emptyState.message).multilineTextAlignment(.center).foregroundStyle(.secondary)
                            // A live search or filter can strand the results even
                            // while the catalog is unreadable, so clearing it must
                            // not depend on whether importing is offered.
                            if !query.search.isEmpty || !query.filters.isEmpty {Button("Clear Filters"){query.filters=[:];query.search=""}}
                            if emptyState.offersImport {
                                Button("Import Samples"){importHub=true}.buttonStyle(StageButtonStyle())
                                Button("Add Audio Unit"){collection="Audio Units";clearTransientQuery()}.buttonStyle(StageButtonStyle())
                                Button("MIDI Routing"){collection="External MIDI";clearTransientQuery()}.buttonStyle(StageButtonStyle())
                            } else {
                                Button("Recover Previous Sound Catalog"){store.recoverPreviousLibrary()}.buttonStyle(StageButtonStyle())
                                    .accessibilityLabel("Recover the previous sound catalog")
                                Text("Settings · Sound Catalog Recovery offers the same action. Samples and current patches are unchanged.").font(StageTheme.font(11)).multilineTextAlignment(.center).foregroundStyle(.secondary)
                            }
                        }.frame(maxWidth:.infinity).padding(24)
                    }
                }.padding(.horizontal,6)
            }
        }.background(StageTheme.panel)
    }
    private var footer:some View {
        HStack(spacing:16) {
            VStack(alignment:.leading,spacing:4) {
                if let selection {
                    Text(selection.collection).lineLimit(1)
                    if let rack=selection.entry?.layer?.importedRack,rack.effectCount>0 {Text("Rack effects: \(rack.effectCount)").foregroundStyle(.secondary).lineLimit(1)}
                    if let provenance=selection.tagOriginSummary {Text(provenance).foregroundStyle(.secondary).lineLimit(1).help((selection.tagOriginDetail ?? provenance)+" · Edit Note Range by right-clicking a sound.")}
                    if let issue=selection.contentIssue {Text(issue.message).foregroundStyle(.secondary).lineLimit(2)}
                    else if let reason=selection.unavailableReason {Text(reason).foregroundStyle(.secondary).lineLimit(2)}
                    else if let note=selection.validationNote {Text(note).foregroundStyle(.secondary).lineLimit(2)}
                    else if !selection.playable {Text("This MainStage patch needs a compatible sound import before it can play here.").foregroundStyle(.secondary)}
                } else {Text(results.count==1 ? "1 sound":"\(results.count) sounds").foregroundStyle(.secondary)}
                if collection == "Audio Units" {
                    #if os(macOS)
                    Text("Installed Mac AUv2/AUv3 instruments · VST3 is not hosted directly").foregroundStyle(.secondary).lineLimit(2)
                    #else
                    Text("Installed iOS AUv3 instruments · Mac plug-ins/libraries require iOS versions").foregroundStyle(.secondary).lineLimit(2)
                    #endif
                }
            }.font(StageTheme.font(12)).frame(maxWidth:.infinity,alignment:.leading)
            if let selection,let issue=selection.contentIssue {
                Button(issue.repairTitle) {
                    if issue.repairsWithFolder {samplesTarget=selection.id;locatingSamples=true}
                    else {locateTarget=selection.id;locating=true}
                }.buttonStyle(StageButtonStyle())
                    .accessibilityLabel(issue.repairsWithFolder ? "Choose the sample folder for \(selection.name)":"Locate the saved file for \(selection.name)")
                    .help(issue.repairsWithFolder ? "Choose the folder that now holds this preset's samples. They are copied into the library; an incomplete folder is refused and nothing changes.":"Choose the same sound file from its current location. It is copied into the library; a different sound is refused.")
            }
            if selection?.entry?.conversionNotes?.isEmpty == false {Button("Import Notes"){showingImportNotes=true}.buttonStyle(StageButtonStyle()).popover(isPresented:$showingImportNotes){ScrollView{VStack(alignment:.leading,spacing:12){ForEach(selection?.entry?.conversionNotes ?? [],id:\.self){Text($0)}}.padding(20)}.frame(width:420,height:300)}}
            Button("Refresh Audio Units") { instruments=ExternalInstrumentRack.instruments(); store.refreshUnavailablePatchInstruments(installed: instruments) }.buttonStyle(StageButtonStyle())
            if collection == "External MIDI" {Button("Refresh"){store.refreshMIDIDestinations()}.buttonStyle(StageButtonStyle())}
            if collection == "Audio Units" {Button("Allow Blocked Loads") {if store.allowAllBlockedAudioUnits() { instruments=ExternalInstrumentRack.instruments() }}.buttonStyle(StageButtonStyle()).help("Explicitly retry plug-ins blocked after failed or interrupted loading")}
            if collection == "Audio Units" {Button("Rescan"){instruments=ExternalInstrumentRack.instruments()}.buttonStyle(StageButtonStyle()).help("Re-scan installed Audio Units; a plug-in installed while StageKeys is running may need a relaunch")}
            Button(auditionToken == nil ? "Audition":"Stop Audition") {
                if let token=auditionToken {store.endAudition(token);auditionToken=nil} else {auditionSelection()}
            }.buttonStyle(StageButtonStyle(selected:auditionToken != nil)).disabled((selection?.playable != true || !store.started || store.patchLoading) && auditionToken == nil).help(!store.started ? "Start audio before auditioning a sound" : store.patchLoading ? "Wait for the patch to finish loading before auditioning" : "Play your keyboard to hear only the selected sound; Cancel restores the original mix")
            Button("Cancel"){cancel()}.buttonStyle(LibraryActionStyle()).help("Close without changing the current module")
            Button(primaryActionTitle){addSelection()}.buttonStyle(LibraryActionStyle(primary:true)).disabled(selection?.playable != true)
                .accessibilityLabel(isReplacing ? "Replace the sound in module \(index+1)":"Add this sound to module \(index+1)")
                .help(isReplacing ? "Replace the sound in this module; Cancel leaves the current sound unchanged.":"Add this sound to the empty module.")
        }.padding(16).frame(height:78)
    }
    private func auditionSelection() {
        store.endAudition(auditionToken);auditionToken=nil
        guard let selection,selection.playable,selection.destination == nil else{return}
        var layer=selection.entry?.layer ?? Layer(name:selection.name,instrument:-1,gain:0.6)
        layer.external=layer.external ?? selection.entry?.sound ?? selection.external
        auditionToken=store.auditionLibrarySound(index,layer,sharedProcessing:selection.entry?.sharedProcessing)
    }
    private func previewRange() {
        guard let selection,selection.playable else{store.previewLibraryRange(index,nil);return}
        var preview=selection.entry?.layer ?? Layer(name:selection.name,instrument:-1,gain:0.5)
        preview.external=preview.external ?? selection.entry?.sound ?? selection.external
        preview.midiDestinationID=preview.midiDestinationID ?? selection.destination?.id
        store.previewLibraryRange(index,preview)
    }
    private func clearHiddenSelection(){if !results.contains(where:{$0.id == selectedID}){selectedID=nil}}
    private func endPreview(){
        store.endAudition(auditionToken)
        auditionToken=nil
        store.previewLibraryRange(index,nil)
    }
    private func cancel(){endPreview();dismiss()}
    private func addSelection(){
        guard let selection,selection.playable else{return}
        endPreview()
        if let entry=selection.entry {store.addLibrarySound(entry,index:index)}
        else if let external=selection.external {store.addExternal(external,index:index)}
        else if let destination=selection.destination {store.addMIDIDestination(destination,index:index)}
        store.requestPluginInterface(index)
        dismiss()
    }
}

private struct LibraryChoiceMenu:View {
    let title:String
    let choices:[String]
    let accessibility:String
    let choose:(String)->Void
    @State private var expanded=false
    var body:some View {
        Button{expanded.toggle()}label:{HStack{Text(title).lineLimit(1);Spacer(minLength:4);Image(systemName:"chevron.down").font(.system(size:13))}.font(StageTheme.font(15)).padding(.horizontal,14).frame(height:46).frame(maxWidth:.infinity).background(StageTheme.raised.opacity(0.22),in:RoundedRectangle(cornerRadius:8)).overlay(RoundedRectangle(cornerRadius:8).stroke(Color.white.opacity(0.09)))}.buttonStyle(.plain).accessibilityLabel(accessibility)
            .popover(isPresented:$expanded,arrowEdge:.bottom){ScrollView{VStack(spacing:2){ForEach(choices,id:\.self){choice in Button{choose(choice);expanded=false}label:{HStack{Text(choice);Spacer();if choice == title{Image(systemName:"checkmark")}}.padding(12).frame(maxWidth:.infinity,alignment:.leading)}.buttonStyle(.plain)}}.padding(6)}.frame(width:230,height:min(CGFloat(choices.count)*45+12,360)).background(StageTheme.panel)}
    }
}
private struct LibraryActionStyle:ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    var primary=false
    func makeBody(configuration:Configuration)->some View {
        configuration.label.font(StageTheme.font(14,weight:.semibold)).frame(width:120,height:44).background(primary ? StageTheme.selected.opacity(enabled ? 0.9 : 0.3) : StageTheme.base,in:RoundedRectangle(cornerRadius:9)).overlay(RoundedRectangle(cornerRadius:9).stroke(Color.white.opacity(0.12))).foregroundStyle(primary ? StageTheme.base : StageTheme.selected).opacity(configuration.isPressed ? 0.7 : 1)
    }
}

private struct SoundRatingControl:View {
    /// A star's tappable box, not its glyph: 44 pt on touch and 28 pt with the
    /// pointer (`StageA11y`). The drawn star stays 12 pt so the row looks the
    /// same, and a rating tap is no longer a 17 pt-wide strip.
    private static var starTarget:CGFloat {
        #if os(iOS)
        return CGFloat(StageA11y.ratingStarTarget(touch: true))
        #else
        return CGFloat(StageA11y.ratingStarTarget(touch: false))
        #endif
    }
    let name:String
    let rating:Int
    let set:(Int)->Void
    @State private var hovering=false
    var body:some View {
        HStack(spacing:0) {
            ForEach(1...5,id:\.self) { star in
                Button {set(rating==star ? 0:star)} label: {
                    ZStack {
                        if star<=rating {Image(systemName:"star.fill").font(.system(size:12))}
                        else if hovering {Image(systemName:"star").font(.system(size:12))}
                        else {Circle().frame(width:3,height:3)}
                    }
                    .frame(width:Self.starTarget,height:Self.starTarget)
                    .contentShape(Rectangle())
                }.buttonStyle(.plain)
                .accessibilityLabel("Rate \(name) \(star) stars")
                .accessibilityValue(star<=rating ? "Selected":"Not selected")
                .help(rating==star ? "Clear rating":"Rate \(star) stars")
            }
        }.onHover{hovering=$0}.accessibilityElement(children:.contain)
        .accessibilityLabel("\(name) rating, \(rating) of 5 stars")
    }
}
