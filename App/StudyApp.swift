import SwiftUI
import UniformTypeIdentifiers
import UIKit
import StudyCore

@main
struct StudyApp: App {
    @UIApplicationDelegateAdaptor(StudyAppNotificationDelegate.self) private var notificationDelegate

    var body: some Scene {
        WindowGroup { initialView }
    }

    @ViewBuilder private var initialView: some View {
#if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--effective-time-preview") {
            EffectiveStudyTimePreview()
        } else if ProcessInfo.processInfo.arguments.contains("--handbook-card-preview") {
            HandbookCardPreview()
        } else if ProcessInfo.processInfo.arguments.contains("--professional-question-preview") {
            ProfessionalQuestionPreview()
        } else if ProcessInfo.processInfo.arguments.contains("--professional-preview") {
            ProfessionalPriorityPreview()
        } else if ProcessInfo.processInfo.arguments.contains("--math-experience-preview") {
            MathExperiencePreview()
        } else if ProcessInfo.processInfo.arguments.contains("--math-reader-preview") {
            MathReaderPreview()
        } else { StudyLaunchView() }
#else
        StudyLaunchView()
#endif
    }
}

private struct StudyLaunchView: View {
    @State private var ready = false

    var body: some View {
        if ready {
            StudyApplicationRoot()
        } else {
            NavigationStack {
                ProgressView("正在恢复学习进度…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(uiColor: .systemGroupedBackground))
                    .navigationTitle("今天").navigationBarTitleDisplayMode(.inline)
            }
            .background(AfterFirstFrame { ready = true }.allowsHitTesting(false))
        }
    }
}

private struct AfterFirstFrame: UIViewControllerRepresentable {
    let ready: () -> Void

    func makeUIViewController(context: Context) -> FrameObserver { FrameObserver(ready: ready) }
    func updateUIViewController(_ controller: FrameObserver, context: Context) {}

    final class FrameObserver: UIViewController {
        private let ready: () -> Void
        private var displayLink: CADisplayLink?
        private var hasPresentedFrame = false

        init(ready: @escaping () -> Void) {
            self.ready = ready
            super.init(nibName: nil, bundle: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard displayLink == nil else { return }
            let link = CADisplayLink(target: self, selector: #selector(frame))
            displayLink = link
            link.add(to: .main, forMode: .common)
        }

        override func viewDidDisappear(_ animated: Bool) {
            super.viewDidDisappear(animated)
            displayLink?.invalidate()
            displayLink = nil
        }

        @objc private func frame() {
            // The first display tick leaves a frame for the lightweight Today page.
            guard hasPresentedFrame else { hasPresentedFrame = true; return }
            displayLink?.invalidate()
            displayLink = nil
            ready()
        }
    }
}

private struct StudyApplicationRoot: View {
    @StateObject private var store = StudyStore()
    @StateObject private var examStore = ExamStore(loadOnInit: false)
    @StateObject private var conceptStore = ConceptStore()
    @StateObject private var powerStore = ConceptStore(subject: .power)
    @StateObject private var flow = StudyFlowStore()
    @StateObject private var mathStore = MathStore()
    @StateObject private var mathExperience = MathExperienceStore()

    var body: some View {
        RootView(store: store, exams: examStore, concepts: conceptStore, power: powerStore, flow: flow, math: mathStore, mathExperience: mathExperience)
            .preferredColorScheme(nil)
    }
}

struct RootView: View {
    @ObservedObject var store: StudyStore
    @ObservedObject var exams: ExamStore
    @ObservedObject var concepts: ConceptStore
    @ObservedObject var power: ConceptStore
    @ObservedObject var flow: StudyFlowStore
    @ObservedObject var math: MathStore
    @ObservedObject var mathExperience: MathExperienceStore
    @StateObject private var handbookComputer = HandbookWordStore(subject: .computer)
    @StateObject private var handbookPower = HandbookWordStore(subject: .power)
    @StateObject private var handbookCircuit = HandbookWordStore(subject: .circuit)
    @StateObject private var handbookMechanics = HandbookWordStore(subject: .mechanics)
    @StateObject private var refinedComputer = RefinedMemoryStore(subject: .computer)
    @StateObject private var refinedPower = RefinedMemoryStore(subject: .power)
    @AppStorage("professional.refined.computer") private var useRefinedComputer = true
    @AppStorage("professional.refined.power") private var useRefinedPower = true
    @StateObject private var studyNovel = StudyNovelStore()
    @StateObject private var professionalComputer = ProfessionalQuestionStore(subject: .computer)
    @StateObject private var professionalPower = ProfessionalQuestionStore(subject: .power)
    @StateObject private var effectiveTime = EffectiveStudyTimeStore()
    @StateObject private var hourly = HourlyStudyTracker()
    @StateObject private var lookup = CardLookupCoordinator()
    @State private var lookupRecap: CardLookupRecap?
    @State private var lookupOpenID: UUID?
    @State private var hourlyPendingArea: EffectiveStudyArea?
    @State private var importing = false
    @State private var selectedTab = 5
    @State private var examPracticing = false
    @State private var professionalPracticing = false
    @State private var professionalRecalling = false
    @State private var showingStudyCards = false
    @State private var showingStudyNovel = false
    @State private var readNextNovelChapter = false
    @AppStorage("handbookFullScreenEnabled") private var handbookFullScreenEnabled = true
    @State private var examOverlay = false
    @State private var professionalOverlay = false
    @State private var professionalEffectiveContentOverlay = false
    @State private var professionalEffectiveBlockedOverlay = false
    @State private var mathEffectiveVisible = false
    @State private var visibleEffectiveArea: EffectiveStudyArea?
    @State private var observedCalendarDay: Date?
    @State private var mathEntryRequest: UUID?
    @State private var mathFormulaEntry = false
    @AppStorage("studyHome.lastStudyArea") private var lastEffectiveStudyArea = ""
    @State private var subject: ConceptSubject = .computer
    @Environment(\.scenePhase) private var scenePhase
    private let clock = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View { breakSheetContent }

    private var tabs: some View {
        TabView(selection: $selectedTab) {
            homeTab
            vocabularyTab
            examTab
            professionalTab
            mathTab
        }
    }

    private var homeTab: some View {
            StudyHomeView(store: store, exams: exams, math: mathExperience,
                          handbookComputer: handbookComputer, handbookPower: handbookPower, handbookCircuit: handbookCircuit,
                          handbookMechanics: handbookMechanics, refinedComputer: refinedComputer, refinedPower: refinedPower,
                          useRefinedComputer: useRefinedComputer, useRefinedPower: useRefinedPower,
                          flow: flow, effectiveTime: effectiveTime, hourly: hourly,
                          importing: $importing, visible: selectedTab == 5 && scenePhase == .active,
                          lastArea: EffectiveStudyArea(rawValue: lastEffectiveStudyArea),
                          day: observedCalendarDay ?? Date(), launch: launch,
                          launchMath: launchMathFromHome, openHour: openHour)
                .tabItem { Label("今天", systemImage: "house") }
                .tag(5)
    }

    private var vocabularyTab: some View {
            StudyView(store: store, importing: $importing, onStart: { began(.vocabulary) })
                .disabled(flow.state.activeArea == .vocabulary && flow.state.isPaused && currentPracticeArea == .vocabulary)
                .tabItem { Label("单词", systemImage: "text.book.closed") }
                .tag(0)
    }

    private var examTab: some View {
            ExamView(store: exams, showingPractice: $examPracticing, onStart: { began(.publicQuestions) },
                     onOverlayChanged: { examOverlay = $0; trackStudyVisibility() },
                     novelStore: studyNovel, onOpenNovel: openNovel)
                .disabled(flow.state.activeArea == .publicQuestions && flow.state.isPaused && examPracticing)
                .task(id: selectedTab == 3) {
                    guard selectedTab == 3 else { return }
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    prepareExamForPractice()
                }
                .tabItem { Label("题库", systemImage: "list.bullet.clipboard") }
                .tag(3)
    }

    private var professionalTab: some View {
            ProfessionalCoursesView(computer: concepts, power: power, subject: $subject,
                                    practicing: $professionalPracticing, recalling: $professionalRecalling,
                                    onStart: { beganProfessional(selectedProfessionalArea) },
                                    onOverlayChanged: { professionalOverlay = $0; trackStudyVisibility() },
                                    onEffectiveOverlayChanged: { learning, blocked in
                                        professionalEffectiveContentOverlay = learning
                                        professionalEffectiveBlockedOverlay = blocked
                                        trackStudyVisibility()
                                    },
                                    objectiveComputer: professionalComputer, objectivePower: professionalPower,
                                    handbookComputer: handbookComputer, handbookPower: handbookPower, handbookCircuit: handbookCircuit,
                                    handbookMechanics: handbookMechanics,
                                    contentDisabled: flow.state.activeArea == selectedProfessionalArea && flow.state.isPaused && (professionalPracticing || professionalRecalling || originalProblemVisible),
                                    segmentBar: AnyView(segmentBar),
                                    fullScreenEnabled: handbookFullScreenBinding,
                                    novelStore: studyNovel, onOpenNovel: openNovel, onLookup: startCardLookup,
                                    refinedComputer: refinedComputer, refinedPower: refinedPower,
                                    showingStudyCards: $showingStudyCards)
                .toolbar(handbookFullScreenActive ? .hidden : .visible, for: .tabBar)
                .tabItem { Label("专业课", systemImage: "books.vertical") }
                .tag(4)
    }

    private var mathProblemQueueVisible: Bool {
        !mathFormulaEntry && Bundle.main.url(forResource: "math-practice", withExtension: "html",
                                             subdirectory: "OriginalPractice") != nil
    }

    private var mathTab: some View {
        Group {
            if mathProblemQueueVisible {
                OriginalPracticeView(subject: .math, singleQueue: true, onLearningChanged: { visible in
                    mathEffectiveVisible = visible
                    syncEffectiveVisibility()
                })
            } else {
                MathExperienceView(store: mathExperience, legacy: math, isVisible: selectedTab == 6,
                                   entryRequest: mathEntryRequest, formulaEntry: mathFormulaEntry,
                                   formulaSlot: hourly.active?.firstPassOnly == true && hourly.active?.accepts("math") == true
                                       ? hourly.active : nil,
                                   onEffectiveVisibilityChanged: { visible in
                                       mathEffectiveVisible = visible
                                       syncEffectiveVisibility()
                                   })
            }
        }
        .onChange(of: selectedTab) { previous, next in
            if previous == 6 && next != 6 { mathFormulaEntry = false }
        }
        .tabItem { Label("数学", systemImage: "function") }
        .tag(6)
    }

    private var decoratedTabs: some View {
        tabs
        .sheet(isPresented: $showingStudyNovel) {
            StudyNovelShelfView(store: studyNovel, records: { novelRecords }, readNext: readNextNovelChapter,
                                prepare: {
                                    exams.loadIfNeeded()
                                    syncNovel()
                                })
        }
        .onChange(of: showingStudyNovel) { _, _ in trackStudyVisibility() }
        .onChange(of: handbookComputer.engine?.record.attempts.last?.id) { _, _ in syncNovel() }
        .onChange(of: handbookPower.engine?.record.attempts.last?.id) { _, _ in syncNovel() }
        .onChange(of: refinedComputer.engine?.record.attempts.last?.id) { _, _ in syncNovel() }
        .onChange(of: refinedPower.engine?.record.attempts.last?.id) { _, _ in syncNovel() }
        .onChange(of: exams.novelAnswerSource) { _, _ in syncNovel() }
        .onChange(of: exams.novelAnswerHead) { _, _ in syncNovel() }
        .background(StudyActivityObserver {
            if acceptsEffectiveTouch { effectiveTime.noteActivity() }
        })
        .safeAreaInset(edge: .top, spacing: 0) {
            if selectedTab != 4 && !handbookFullScreenActive { segmentBar }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if let slot = visibleHourlySlot {
                if hourly.active == nil {
                    Button {
                        hourly.dismissSettlement()
                        selectedTab = 5
                    } label: {
                        Label("本轮封盘 · 已交付 \(slot.credited)/\(slot.target)", systemImage: "clock.badge.checkmark")
                            .font(.footnote.monospacedDigit()).frame(maxWidth: .infinity).padding(.vertical, 8)
                    }.buttonStyle(.plain).background(.bar)
                } else { HourlyStudyHeader(slot: slot) }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let slot = visibleHourlySlot { HourlyStudyProgress(slot: slot) }
        }
        .statusBarHidden(handbookFullScreenActive)
        .onAppear {
            refreshCalendars()
            trackStudyVisibility()
            syncExamPolicy()
            if let pending = StudyAppNotificationDelegate.takePendingLookup() { lookupOpenID = pending }
            if scenePhase == .active { resumeLookupIfNeeded() }
            hourly.scene(active: scenePhase == .active)
        }
    }

    private func syncNovel() {
        // Catch up together in timestamp order when a saved public source is loaded.
        guard studyNovel.active != nil, exams.isLoaded || !exams.hasSavedBank else { return }
        studyNovel.sync(novelRecords)
    }

    private func openNovel(_ readNow: Bool) {
        readNextNovelChapter = readNow
        showingStudyNovel = true
    }

    private var novelRecords: StudyNovelProgress.Records {
        var result: StudyNovelProgress.Records = [:]
        if let source = exams.novelAnswerSource {
            result[source] = exams.novelAnswerHistory
        }
        if let engine = handbookComputer.engine, !engine.usesDualFSRS, !handbookComputer.blocked {
            result["computer"] = engine.record.attempts.map { StudyNovelActivity($0, subject: "computer") }
        }
        if let engine = handbookPower.engine, !engine.usesDualFSRS, !handbookPower.blocked {
            result["power"] = engine.record.attempts.map { StudyNovelActivity($0, subject: "power") }
        }
        // Keep both editions' append-only cursors, even when the other one is selected.
        // Read only durable self-assessments, never presentations, flips or familiar marks.
        for (source, refined) in [("refined.computer", refinedComputer), ("refined.power", refinedPower)] {
            if !refined.blocked, let engine = refined.engine {
                result[source] = engine.record.attempts.map { StudyNovelActivity($0, subject: source) }
            }
        }
        return result
    }

    private func selectedRefined(_ course: ConceptSubject) -> RefinedMemoryStore? {
        switch course {
        case .computer: return useRefinedComputer ? refinedComputer : nil
        case .power: return useRefinedPower ? refinedPower : nil
        case .circuit, .mechanics: return nil
        }
    }

    private var refinedVisible: Bool {
        guard let refined = selectedRefined(subject) else { return false }
        return professionalRecalling && professionalEffectiveContentOverlay && !professionalEffectiveBlockedOverlay
            && !refined.blocked && refined.presentation != nil
    }

    private var originalProblemVisible: Bool {
        (subject == .circuit || subject == .mechanics ||
            (OriginalPracticeSubject.offersQuestionFirst && !showingStudyCards)) && !professionalRecalling &&
            professionalEffectiveContentOverlay && !professionalEffectiveBlockedOverlay
    }

    private var tabVisibilityContent: some View {
        decoratedTabs
        .onChange(of: selectedTab) { _, _ in
            professionalEffectiveContentOverlay = false
            professionalEffectiveBlockedOverlay = false
            trackStudyVisibility()
        }
        .onChange(of: importing) { _, _ in trackStudyVisibility() }
        .onChange(of: examPracticing) { _, _ in trackStudyVisibility() }
        .onChange(of: professionalPracticing) { _, _ in trackStudyVisibility() }
        .onChange(of: professionalRecalling) { _, _ in trackStudyVisibility() }
    }

    private var subjectVisibilityContent: some View {
        tabVisibilityContent
        .onChange(of: subject) { _, _ in
            professionalEffectiveContentOverlay = false
            professionalEffectiveBlockedOverlay = false
            trackStudyVisibility()
        }
        .onChange(of: currentPracticeArea) { _, _ in trackStudyVisibility() }
        .onChange(of: flow.state.isPaused) { _, _ in syncEffectiveVisibility() }
        .onChange(of: flow.state.needsBreak) { _, _ in syncEffectiveVisibility() }
    }

    private var errorVisibilityContent: some View {
        subjectVisibilityContent
        .onChange(of: store.error) { _, _ in syncEffectiveVisibility() }
        .onChange(of: mathExperience.error) { _, _ in syncEffectiveVisibility() }
    }

    private var clockContent: some View {
        errorVisibilityContent
        .onReceive(clock) { _ in
            if scenePhase == .active { refreshCalendars() }
            trackStudyVisibility()
            effectiveTime.tick()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            refreshCalendars(force: true)
        }
        .onChange(of: store.analysis?.conservativeEnabled) { _, _ in syncExamPolicy() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { lookup.didEnterBackground() }
            if phase == .active { resumeLookupIfNeeded() }
            hourly.scene(active: phase == .active)
            if phase != .active {
                // Clear a recent touch even when the previous visible area was nil.
                visibleEffectiveArea = nil
                effectiveTime.setVisibleArea(nil)
            }
            trackStudyVisibility()
            if phase == .active { refreshCalendars() }
        }
    }

    private var hourlyContent: some View {
        clockContent
            .onReceive(NotificationCenter.default.publisher(for: HourlyStudyAnswer.committed)) {
                guard scenePhase == .active,
                      let answer = $0.userInfo?["answer"] as? HourlyStudyAnswer,
                      let area = EffectiveStudyArea(rawValue: answer.area),
                      visibleEffectiveArea == area else { return }
                if let active = hourly.active, active.accepts(answer.area) {
                    // The deadline counts study cards, not the Web course's original questions.
                    guard active.firstPassOnly != true || (area != .circuit && area != .mechanics) else { return }
                    hourly.record(answer)
                } else { hourly.ordinaryInteraction(area: area, now: answer.at) }
            }
            .onOpenURL { url in
                if let id = CardLookupSession.returnID(from: url) {
                    requestLookupReturn(id)
                } else { handleHourlyURL(url) }
            }
            .onReceive(NotificationCenter.default.publisher(for: StudyAppNotificationDelegate.openedLookup)) { notification in
                guard let id = notification.object as? UUID else { return }
                _ = StudyAppNotificationDelegate.takePendingLookup()
                requestLookupReturn(id)
            }
            .onChange(of: lookupCardPresentation?.id) { _, _ in
                if let session = lookup.session, !lookupStillActive(session) {
                    finishLookup(session.id)
                }
            }
            .onChange(of: lookupRecap?.id) { _, _ in trackStudyVisibility() }
            .sheet(item: $lookupRecap) { recap in
                CardLookupRecapView(card: recap, submit: { confirmLookup(recap.session, text: $0) },
                                    cancel: { finishLookup(recap.id) })
            }
            .sheet(item: $hourly.warmup, onDismiss: continueHourlyAfterWarmup) { card in
                HourlyStudyWarmupView(card: card, touched: { hourly.warmupInteraction() }, continueStudy: {
                    hourly.closeWarmup()
                })
            }
    }

    private var importContent: some View {
        hourlyContent
        .fileImporter(isPresented: $importing, allowedContentTypes: [.data, .json]) { result in
            switch result {
            case .success(let url): store.importContent(from: url)
            case .failure(let error): store.error = error.localizedDescription
            }
        }
        .alert("请检查", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("知道了", role: .cancel) { store.error = nil }
        } message: { Text(store.error ?? "") }
    }

    private var breakSheetContent: some View {
        importContent
        .sheet(isPresented: Binding(
            get: { flow.state.needsBreak && selectedTab != 5 },
            set: { _ in }
        )) {
            VStack(spacing: 24) {
                Image(systemName: "checkmark.circle").font(.system(size: 48)).foregroundStyle(.green)
                Text("这 5 分钟到这里就好").font(.title2.bold())
                Text("当前题和剩余任务都在。没做完的不会算作学会，下次继续。")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button("先休息，回到首页") {
                    flow.finish()
                    selectedTab = 5
                }.buttonStyle(.borderedProminent)
                Button("再学 5 分钟") {
                    flow.extendFiveMinutes()
                    trackStudyVisibility()
                }.buttonStyle(.bordered)
            }.padding(28).presentationDetents([.medium]).interactiveDismissDisabled()
        }
    }

    private var handbookFullScreenActive: Bool {
        selectedTab == 4 && professionalRecalling && handbookFullScreenBinding.wrappedValue
    }
    private var handbookFullScreenBinding: Binding<Bool> {
        // Keep the shared resume/break controls reachable while learning is paused.
        Binding(get: { handbookFullScreenEnabled && !flow.state.isPaused && !flow.state.needsBreak },
                set: { handbookFullScreenEnabled = $0 })
    }
    private func trackStudyVisibility() {
        if let area = currentPracticeArea, area != flow.state.activeArea {
            flow.followNavigation(to: area)
            if flow.error != nil || flow.state.activeArea != area {
                selectedTab = 5
            }
        }
        let professionalObscured = professionalOverlay && !refinedVisible && !originalProblemVisible
        let overlay = importing || showingStudyNovel || lookupRecap != nil || (selectedTab == 3 && examOverlay) || (selectedTab == 4 && professionalObscured)
        let visible = scenePhase == .active && !overlay && currentPracticeArea == flow.state.activeArea
            && currentPracticeArea != nil
        flow.setVisible(visible)
        store.setStudyScreenVisible(scenePhase == .active && selectedTab == 0 && !importing
            && !flow.state.isPaused && !flow.state.needsBreak)
        syncEffectiveVisibility()
    }

    /// Track actual learning content independently from the existing optional
    /// five-minute segment and the English scheduling/timing journal.
    private var effectiveScreen: EffectiveStudyScreen {
        var screen = EffectiveStudyScreen()
        screen.foreground = scenePhase == .active
        screen.globalBlocked = importing || showingStudyNovel || lookupRecap != nil || flow.state.needsBreak
        switch selectedTab {
        case 0: screen.tab = .vocabulary
        case 3: screen.tab = .publicQuestions
        case 4: screen.tab = .professional
        case 5: screen.tab = .home
        case 6: screen.tab = .math
        default: screen.tab = .other
        }
        screen.vocabularyVisible = store.sessionStarted && store.currentWord != nil
        screen.vocabularyPaused = flow.state.activeArea == .vocabulary && flow.state.isPaused
        screen.vocabularyBlocked = store.error != nil
        screen.publicVisible = examPracticing && (exams.currentQuestion != nil || exams.isShowingResult)
        screen.publicPaused = flow.state.activeArea == .publicQuestions && flow.state.isPaused
        screen.publicBlocked = examOverlay
        screen.professionalArea = effectiveProfessionalArea
        screen.professionalLearningOverlay = professionalEffectiveContentOverlay
        screen.professionalBlocked = professionalEffectiveBlockedOverlay
        screen.professionalPaused = flow.state.activeArea == selectedProfessionalArea && flow.state.isPaused
        if originalProblemVisible {
            screen.professionalLearningOverlay = !screen.professionalPaused
        } else if selectedRefined(subject) != nil {
            // A retained legacy presentation or an open directory is not the new study face.
            screen.professionalLearningOverlay = false
            screen.professionalVisible = refinedVisible
        } else if professionalRecalling {
            screen.professionalVisible = handbookStore(for: subject).engine?.presentation != nil
        } else if professionalPracticing, subject == .computer || subject == .power {
            let selected = subject == .computer ? professionalComputer : professionalPower
            screen.professionalVisible = selected.engine?.presentation != nil
        }
        screen.mathVisible = mathEffectiveVisible
        screen.mathBlocked = !mathProblemQueueVisible && mathExperience.error != nil
        return screen
    }

    private var effectiveProfessionalArea: EffectiveStudyArea {
        switch subject { case .computer: return .computer; case .power: return .power; case .circuit: return .circuit; case .mechanics: return .mechanics }
    }

    private var acceptsEffectiveTouch: Bool { effectiveScreen.acceptsInteraction }

    private func syncEffectiveVisibility() {
        let next = effectiveScreen.area
        hourly.timeVisible(next)
        guard next != visibleEffectiveArea else { return }
        visibleEffectiveArea = next
        if let next, lastEffectiveStudyArea != next.rawValue { lastEffectiveStudyArea = next.rawValue }
        effectiveTime.setVisibleArea(next)
    }
    private func prepareExamForPractice() {
        exams.preparePocketRelearningIfNeeded()
        syncExamPolicy()
        exams.refreshStudyDate()
    }

    private func syncExamPolicy() {
        exams.setPolicy(conservative: store.analysis?.conservativeEnabled ?? true)
    }

    private func refreshCalendars(force: Bool = false) {
        let day = Calendar.current.startOfDay(for: Date())
        guard force || observedCalendarDay != day else { return }
        observedCalendarDay = day
        store.refreshStudyDate()
        exams.refreshStudyDate()
        concepts.refreshStudyDate()
        power.refreshStudyDate()
    }

    private var currentPracticeArea: StudyArea? {
        if selectedTab == 0, store.sessionStarted, store.currentWord != nil { return .vocabulary }
        if selectedTab == 3, examPracticing, exams.currentQuestion != nil { return .publicQuestions }
        if selectedTab == 4, originalProblemVisible { return selectedProfessionalArea }
        if selectedTab == 4, professionalRecalling {
            if selectedRefined(subject) != nil { return refinedVisible ? selectedProfessionalArea : nil }
            if handbookStore(for: subject).engine?.presentation != nil { return selectedProfessionalArea }
        }
        if selectedTab == 4, professionalPracticing {
            guard subject == .computer || subject == .power else { return nil }
            let selected = subject == .computer ? professionalComputer : professionalPower
            if selected.engine?.presentation != nil { return selectedProfessionalArea }
        }
        return nil
    }

    private var selectedProfessionalArea: StudyArea {
        switch subject { case .computer: return .computer; case .power: return .power; case .circuit: return .circuit; case .mechanics: return .mechanics }
    }

    private func began(_ area: StudyArea) {
        if flow.state.activeArea == area { flow.resume() }
        else { flow.begin(area: area, mode: .standard) }
        trackStudyVisibility()
    }

    private func beganProfessional(_ area: StudyArea) {
        flow.enterProfessionalPractice(area: area)
        trackStudyVisibility()
    }

    private var visibleHourlySlot: HourlyStudyPlan.Slot? {
        guard let slot = hourly.active ?? hourly.settled,
              let area = visibleEffectiveArea, slot.accepts(area.rawValue) else { return nil }
        return slot
    }

    private func openHour(_ window: HourlyStudyPlan.Window, _ requested: EffectiveStudyArea,
                          _ firstPassTarget: Int? = nil, _ freeSubject: Bool = false) {
        let saved = hourly.plan.slot(window)
        let area = freeSubject ? requested : (saved?.area.flatMap(EffectiveStudyArea.init(rawValue:)) ?? requested)
        // Older saved slots may point to an original-question course. Route there
        // without opening a card-count goal or drawing warmup cards from its old deck.
        if area == .circuit || area == .mechanics ||
            (OriginalPracticeSubject.offersQuestionFirst && (area == .computer || area == .power)) {
            routeHourlyStudy(area)
            return
        }
        let engine: HandbookWordEngine?
        switch area {
        case .computer: engine = useRefinedComputer ? nil : handbookComputer.engine
        case .power: engine = useRefinedPower ? nil : handbookPower.engine
        default: engine = nil
        }
        hourly.open(window, area: area, card: engine?.hourlyWarmup(seed: window.endingHour), firstPassTarget: firstPassTarget, freeSubject: freeSubject)
        guard hourly.active?.start == window.start, hourly.active?.area == area.rawValue else { return }
        if hourly.warmup != nil { hourlyPendingArea = area }
        else { routeHourlyStudy(area) }
    }

    private func continueHourlyAfterWarmup() {
        defer { hourlyPendingArea = nil }
        guard let area = hourlyPendingArea, let slot = hourly.active, slot.area == area.rawValue,
              slot.firstCardInteraction != nil, Date() < slot.end else { return }
        routeHourlyStudy(area)
    }

    private func routeHourlyStudy(_ area: EffectiveStudyArea) {
        if effectiveScreen.area == area { return }
        if let route = StudyArea(rawValue: area.rawValue) { launch(route, .standard) }
        else { launchMathFromHome(formula: hourly.active?.firstPassOnly == true) }
        syncEffectiveVisibility()
    }

    private func handbookStore(for subject: ConceptSubject) -> HandbookWordStore {
        switch subject {
        case .computer: return handbookComputer
        case .power: return handbookPower
        case .circuit: return handbookCircuit
        case .mechanics: return handbookMechanics
        }
    }

    private var lookupCardPresentation: HandbookCardPresentation? {
        guard let pending = lookup.session, let course = ConceptSubject(rawValue: pending.subject),
              selectedRefined(course) == nil else { return nil }
        return handbookStore(for: course).engine?.presentation
    }

    private func lookupStillActive(_ session: CardLookupSession) -> Bool {
        guard let subject = ConceptSubject(rawValue: session.subject), selectedRefined(subject) == nil,
              let current = handbookStore(for: subject).engine?.presentation else { return false }
        return session.matches(subject: subject.rawValue, cardID: current.cardID, presentationID: current.id)
    }

    private func startCardLookup(_ course: ConceptSubject, _ card: HandbookCard, _ presented: HandbookCardPresentation) -> Bool {
        let now = Date()
        if let pending = lookup.session,
           pending.matches(subject: course.rawValue, cardID: card.id, presentationID: presented.id) {
            requestLookupReturn(pending.id)
            return true
        }
        var position: CardLookupSession.Progress?
        if let slot = hourly.active, slot.accepts(course.rawValue), now < slot.end, slot.credited < slot.target {
            position = .init(index: slot.credited + 1, target: slot.target, slotStart: slot.start)
        }
        let next = CardLookupSession(subject: course.rawValue, cardID: card.id,
                                     presentationID: presented.id, startedAt: now, progress: position)
        guard lookupStillActive(next) else { return false }
        do {
            try lookup.start(next, prompt: CardLookupSession.prompt(subject: course.shortTitle, title: card.title,
                                                                    question: card.prompt, answer: card.answerSummary))
        } catch { return false }
        hourly.setLookup(next, now: now)
        lookup.scheduleReminder(for: next)
        return true
    }

    private func requestLookupReturn(_ id: UUID) {
        guard lookup.session?.id == id else { return }
        lookupOpenID = id
        if scenePhase == .active { resumeLookupIfNeeded() }
    }

    private func resumeLookupIfNeeded() {
        guard let pending = lookup.session, lookupRecap == nil else { return }
        let now = Date()
        guard lookupOpenID == pending.id || pending.leftApp || pending.returnedAt != nil || now >= pending.deadline else {
            hourly.setLookup(pending, now: now)
            return
        }
        lookupOpenID = nil
        guard lookupStillActive(pending), let course = ConceptSubject(rawValue: pending.subject),
              let card = handbookStore(for: course).engine?.currentCard,
              let resumed = lookup.returnToCard(id: pending.id, now: now) else {
            finishLookup(pending.id)
            return
        }
        if let position = pending.progress, hourly.active == nil,
           let area = EffectiveStudyArea(rawValue: pending.subject),
           let window = HourlyStudyPlan.window(at: now), window.start == position.slotStart,
           hourly.plan.slot(window)?.accepts(course.rawValue) == true, hourly.plan.slot(window)?.firstCardInteraction != nil {
            let saved = hourly.plan.slot(window)
            hourly.open(window, area: area, card: nil, firstPassTarget: saved?.firstPassOnly == true ? saved?.target : nil, freeSubject: saved?.freeSubject == true, now: now)
        }
        hourly.setLookup(nil, now: now)
        subject = course
        showingStudyCards = true
        professionalPracticing = false
        professionalRecalling = true
        selectedTab = 4
        lookupRecap = .init(session: resumed, title: card.title, question: card.prompt)
        if let area = StudyArea(rawValue: course.rawValue) { flow.enterProfessionalPractice(area: area) }
        trackStudyVisibility()
    }

    private func confirmLookup(_ session: CardLookupSession, text: String) -> Bool {
        guard lookup.session?.id == session.id, lookupStillActive(session), scenePhase == .active,
              let course = ConceptSubject(rawValue: session.subject),
              let answer = handbookStore(for: course).recordLookupRecap(session, recap: text) else { return false }
        if let position = session.progress, hourly.active?.start == position.slotStart { hourly.record(answer) }
        finishLookup(session.id)
        return true
    }

    private func finishLookup(_ id: UUID) {
        guard lookup.session?.id == id else { return }
        lookup.finish(id: id)
        if lookupRecap?.id == id { lookupRecap = nil }
        if lookupOpenID == id { lookupOpenID = nil }
        hourly.setLookup(nil)
        trackStudyVisibility()
    }

    private func handleHourlyURL(_ url: URL) {
        guard url.scheme == "xklstudy", url.host == "hourly",
              let stamp = Int(url.lastPathComponent) else { return }
        let now = Date()
        guard let window = HourlyStudyPlan.window(at: now), Int(window.start.timeIntervalSince1970) == stamp,
              let slot = hourly.plan.slot(window), let key = slot.area,
              let area = EffectiveStudyArea(rawValue: key) else {
            if hourly.active == nil { selectedTab = 5 }
            return
        }
        if hourly.warmup != nil { return }
        openHour(window, area, slot.firstPassOnly == true ? slot.target : nil, slot.freeSubject == true)
    }

    private func launchMathFromHome() { launchMathFromHome(formula: false) }

    private func launchMathFromHome(formula: Bool) {
        guard !flow.state.needsBreak else { return }
        mathFormulaEntry = formula
        mathEntryRequest = UUID()
        selectedTab = 6
    }

    private func launch(_ area: StudyArea, _ mode: StudySegmentMode) {
        refreshCalendars()
        // Starting/resuming goes through the existing stores; navigation never grades.
        switch area {
        case .vocabulary:
            guard store.canLearn else { selectedTab = 0; return }
            store.start(date: Date())
            guard store.error == nil else { return }
        case .publicQuestions:
            prepareExamForPractice()
            guard exams.bank != nil, !exams.storageBlocked else { selectedTab = 3; return }
            if !exams.sessionIsActive { exams.start(in:exams.defaultPracticeLane) }
            guard exams.error == nil else { selectedTab = 3; return }
            examPracticing = true
        case .computer, .power:
            let course: ConceptSubject = area == .computer ? .computer : .power
            subject = course
            professionalPracticing = false
            if OriginalPracticeSubject.offersQuestionFirst {
                showingStudyCards = false
                professionalRecalling = false
                break
            }
            if let refined = selectedRefined(course) {
                guard !refined.blocked, refined.engine != nil else { professionalRecalling = false; selectedTab = 4; return }
                refined.start()
                guard !refined.blocked, refined.presentation != nil else { professionalRecalling = false; selectedTab = 4; return }
            } else {
                let original = handbookStore(for: course)
                guard !original.blocked, original.engine != nil else { professionalRecalling = false; selectedTab = 4; return }
                original.start()
                guard !original.blocked, original.error == nil else { professionalRecalling = false; selectedTab = 4; return }
            }
            professionalRecalling = true
        case .circuit, .mechanics:
            let course: ConceptSubject = area == .circuit ? .circuit : .mechanics
            showingStudyCards = false
            subject = course
            professionalPracticing = false
            professionalRecalling = false
        }
        flow.begin(area: area, mode: mode)
        guard flow.error == nil, flow.state.activeArea == area else { selectedTab = 5; return }
        selectedTab = area.tab
        trackStudyVisibility()
    }

    @ViewBuilder private var segmentBar: some View {
        if currentPracticeArea != nil, currentPracticeArea == flow.state.activeArea {
            HStack(spacing: 12) {
                if flow.state.isPaused {
                    Button("继续这一段", systemImage: "play.fill") { flow.resume(); trackStudyVisibility() }
                } else {
                    Text(flow.state.mode == .fiveMinutes ? "先学 5 分钟" : "随时可以暂停")
                        .font(.subheadline)
                }
                Spacer()
                Text(segmentTime).font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                Button("暂停") { flow.pause(); selectedTab = 5; trackStudyVisibility() }
                    .font(.subheadline.weight(.medium))
            }
            .padding(.horizontal, 20).padding(.vertical, 10).background(.bar)
        }
    }

    private var segmentTime: String {
        let seconds = max(0, Int(flow.state.elapsedSeconds))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

struct StudyView: View {
    @ObservedObject var store: StudyStore
    @Binding var importing: Bool
    var onStart: () -> Void = {}
    @AppStorage("studyHapticsEnabled") private var hapticsEnabled = true
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @ScaledMetric(relativeTo: .body) private var scaledActionHeight: CGFloat = 48
    @ScaledMetric(relativeTo: .footnote) private var scaledUndoHeight: CGFloat = 34

    private var actionHeight: CGFloat { verticalSizeClass == .compact ? 48 : scaledActionHeight }
    private var undoHeight: CGFloat { verticalSizeClass == .compact ? 30 : scaledUndoHeight }

    private var canRevealFromBackground: Bool {
        store.canLearn && store.sessionStarted && store.currentWord != nil &&
            store.info.revealed == 0 && !store.supplementVisible
    }

    var body: some View {
        NavigationStack {
            GeometryReader { viewport in
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        if store.deck == nil {
                            ContentUnavailableView {
                                Label("导入词库与进度", systemImage: "square.and.arrow.down")
                            } description: {
                                Text("选择为你准备的 .xklcontent 文件。导入后可离线使用，原有学习记录会保留。")
                            } actions: {
                                Button("选择文件") { importing = true }.buttonStyle(.borderedProminent)
                            }
                        } else if !store.canLearn {
                            ContentUnavailableView("先完成学习接力", systemImage: "arrow.triangle.2.circlepath",
                                                   description: Text(store.syncStatus))
                        } else if !store.sessionStarted {
                            Text("每课 25 个新词").font(.title2.bold())
                            Text("先复习，再学新词。到期复习不设数量上限。")
                                .foregroundStyle(.secondary)
                        } else if let word = store.currentWord {
                            taskProgress
                            Text(word.word).font(.system(.largeTitle, design: .rounded).weight(.semibold))
                                .textSelection(.enabled).accessibilityAddTraits(.isHeader)
                            if store.info.revealed != 0 {
                                meanings(word)
                                if store.supplementVisible {
                                    Text("补看整个词。漏了另一个核心意思才算没背全，不要求补齐中文近义词。")
                                        .foregroundStyle(.secondary)
                                    Text(store.info.stage > 0 ? "完成后继续原有强化。" : "完成后安排一次间隔核对。")
                                        .font(.footnote).foregroundStyle(.secondary)
                                }
                                if !word.expanded.isEmpty {
                                    DisclosureGroup("其他义项与补充") {
                                        Text(word.expanded).font(.body).textSelection(.enabled).padding(.top, 8)
                                    }
                                }
                                if !word.originalDefinitionText.isEmpty {
                                    DisclosureGroup("原释义核对（选读）") {
                                        Text(word.originalDefinitionText).font(.body).textSelection(.enabled).padding(.top, 8)
                                    }
                                }
                            } else {
                                Text("回想这个词的核心意思，点击空白处显示。近义译法不必逐字背全。")
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            ContentUnavailableView("本次任务已完成", systemImage: "checkmark.circle",
                                                   description: Text("已保存进度。到期的复习会继续出现。"))
                            if let prompt=store.feedbackPrompt {
                                TaskFeedbackView(store:store,prompt:prompt).id(prompt.taskID)
                            }
                        }
                    }
                    .frame(maxWidth: 680, alignment: .leading)
                    .padding(24)
                    .frame(maxWidth: .infinity, minHeight: viewport.size.height, alignment: .top)
                    .background { revealBackground }
                }
                .id(store.info.revision)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if store.deck != nil && store.canLearn { fixedActions }
            }
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("已熟悉") {
                        guard canRevealFromBackground else { return }
                        performStudyAction { store.answer(2) }
                    }
                    .font(.callout.weight(.medium))
                    .frame(minWidth: 44, minHeight: 44)
                    .disabled(!canRevealFromBackground)
                    .opacity(store.sessionStarted && store.currentWord != nil && store.canLearn ? 1 : 0)
                    .accessibilityLabel("已熟悉，不再复习")
                    .accessibilityHint("标记后可用底部的撤销按钮恢复")
                    .accessibilityHidden(!store.sessionStarted || store.currentWord == nil || !store.canLearn)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
                store.refreshStudyDate()
            }
        }
    }

    private var taskProgress: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("已完成 \(store.info.completed) 词 · 待完成 \(store.info.total_remaining) 词")
                .font(.subheadline).foregroundStyle(.secondary)
            HStack {
                Text("新词剩余 \(store.info.new_remaining)")
                Spacer()
                Text("复习剩余 \(store.info.review_remaining)")
            }.font(.caption).foregroundStyle(.secondary)
            if store.info.stage > 0 {
                Text("本轮强化 \(store.info.stage)/7").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            } else if store.info.partial_pending != 0 {
                Text("漏义核对").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
        }
    }

    private var fixedActions: some View {
        VStack(spacing: 0) {
            Divider()
            VStack(spacing: 8) {
                // Reserve every slot even when its action is unavailable. Showing
                // an answer, expanding meanings or enabling undo never moves it.
                if verticalSizeClass == .compact {
                    HStack(spacing: 10) { firstAction; secondAction; thirdAction }
                } else {
                    VStack(spacing: 10) { firstAction; secondAction; thirdAction }
                }
                Button("撤销上一次“熟悉”", systemImage: "arrow.uturn.backward") {
                    performStudyAction { store.undoFamiliar() }
                }
                .font(.footnote)
                .frame(maxWidth: .infinity)
                .frame(height: undoHeight)
                .opacity(store.info.can_undo != 0 && store.sessionStarted ? 1 : 0)
                .disabled(store.info.can_undo == 0 || !store.sessionStarted)
                .accessibilityHidden(store.info.can_undo == 0 || !store.sessionStarted)
            }
            .frame(maxWidth: 680)
            .padding(.horizontal, 24)
            .padding(.top, 12)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity)
        }
        .background { revealBackground }
    }

    private var revealBackground: some View {
        // The tap target sits behind controls, including reserved empty slots;
        // it never handles a grading button's tap or advances a revealed card.
        Color(uiColor: .systemBackground)
            .contentShape(Rectangle())
            .onTapGesture {
                guard canRevealFromBackground else { return }
                performStudyAction { store.reveal() }
            }
            .allowsHitTesting(canRevealFromBackground)
            .accessibilityHidden(true)
    }

    @ViewBuilder private var firstAction: some View {
        if !store.sessionStarted {
            actionButton(store.info.has_task != 0 ? "继续学习" : "开始学习", icon: "play.fill", color: .accentColor) {
                performStudyAction { store.start(date: Date()) }
                if store.error == nil { onStart() }
            }
        } else if store.currentWord == nil {
            actionButton("查看后续任务", icon: "arrow.right", color: .accentColor) {
                performStudyAction { store.start(date: Date()) }
                if store.error == nil { onStart() }
            }
        } else if store.supplementVisible {
            actionButton("补看完成", icon: "checkmark", color: .green) {
                performStudyAction { store.confirmSupplement() }
            }
        } else if store.info.revealed == 0 {
            actionButton("显示释义", icon: "eye", color: .accentColor) {
                performStudyAction { store.reveal() }
            }
        } else {
            actionButton("全会", icon: "checkmark", color: .green) {
                performStudyAction { store.answer(0) }
            }
        }
    }

    @ViewBuilder private var secondAction: some View {
        if !store.sessionStarted || store.currentWord == nil {
            emptyAction
        } else if store.supplementVisible {
            actionButton("返回判断", icon: "arrow.uturn.backward", color: .accentColor) {
                performStudyAction { store.cancelSupplement() }
            }
        } else if store.info.revealed == 0 {
            emptyAction
        } else {
            actionButton("没背全", icon: "text.badge.plus", color: .orange) {
                performStudyAction { store.beginSupplement() }
            }
        }
    }

    @ViewBuilder private var thirdAction: some View {
        if store.sessionStarted && store.currentWord != nil && store.info.revealed != 0 && !store.supplementVisible {
            actionButton("不认识", icon: "arrow.counterclockwise", color: .accentColor) {
                performStudyAction { store.answer(1) }
            }
        } else { emptyAction }
    }

    private var emptyAction: some View {
        Color.clear.frame(maxWidth: .infinity).frame(height: actionHeight)
            .allowsHitTesting(false).accessibilityHidden(true)
    }

    private func performStudyAction(_ action: () -> Void) {
        let revision = store.info.revision
        let revealed = store.info.revealed
        let supplement = store.supplementVisible
        action()
        guard hapticsEnabled,
              revision != store.info.revision || revealed != store.info.revealed || supplement != store.supplementVisible else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred(intensity: 0.6)
    }

    private func meanings(_ word: StudyWord) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("按意思回想，不要求逐字复述中文。")
                .font(.footnote).foregroundStyle(.secondary)
            ForEach(Array(word.core.enumerated()), id: \.offset) { index, meaning in
                VStack(alignment: .leading, spacing: 7) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if word.core.count > 1 { Text("\(index + 1)").foregroundStyle(.secondary) }
                        if !meaning.pos.isEmpty { Text(meaning.pos).font(.subheadline).foregroundStyle(.secondary) }
                        Text(meaning.meaning).font(.title3).fixedSize(horizontal: false, vertical: true)
                    }
                    if store.supplementVisible {
                        Toggle("刚才漏了这个义（选填）",isOn:Binding(
                            get:{store.selectedMissingMeanings.contains(index)},
                            set:{if $0 {store.selectedMissingMeanings.insert(index)} else {store.selectedMissingMeanings.remove(index)}}))
                            .font(.subheadline).tint(.orange)
                    }
                    if !meaning.cue.isEmpty { Text(meaning.cue).font(.body).foregroundStyle(.secondary) }
                    let explanation = meaning.explanation?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let usageLabels = (meaning.usageLabels ?? []).map {
                        $0.trimmingCharacters(in: .whitespacesAndNewlines)
                    }.filter { !$0.isEmpty }
                    if explanation?.isEmpty == false || !usageLabels.isEmpty {
                        DisclosureGroup("解释与用法") {
                            VStack(alignment: .leading, spacing: 8) {
                                if let explanation, !explanation.isEmpty {
                                    Text(explanation).font(.body).textSelection(.enabled)
                                }
                                if !usageLabels.isEmpty {
                                    Text(usageLabels.joined(separator: "；"))
                                        .font(.body).foregroundStyle(.secondary).textSelection(.enabled)
                                }
                            }.padding(.top, 8)
                        }
                    }
                }.textSelection(.enabled)
            }
            if let source=word.sourceLabel {
                Text(source).font(.caption).foregroundStyle(word.meaningPending == true ? Color.orange:Color.secondary)
            }
            if let english=word.supportingEnglish, !english.isEmpty {
                DisclosureGroup("英文依据（选读）") {
                    Text(english).font(.body).foregroundStyle(.secondary).textSelection(.enabled).padding(.top,8)
                }
            }
        }
    }

    private func actionButton(_ title: String, icon: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.body.weight(.medium))
                .lineLimit(2).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: actionHeight)
                .padding(.horizontal, 16)
                .foregroundStyle(color)
                .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}

struct SyncView: View {
    @ObservedObject var store: StudyStore
    @ObservedObject var bluetooth: BluetoothLink

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Label(store.canLearn ? "在 iPhone 上学习" : "学习接力", systemImage: "iphone.and.arrow.forward")
                    Text(store.syncStatus)
                    if store.conflictCount > 0 {
                        Text("保存了 \(store.conflictCount) 份冲突记录，没有自动覆盖。请先导出记录再处理。")
                            .foregroundStyle(.orange)
                    }
                }
                Section("小设备") {
                    Text(bluetooth.status).foregroundStyle(.secondary)
                    if bluetooth.selectedID == nil {
                        Button(bluetooth.scanning ? "停止搜索" : "搜索设备") {
                            if bluetooth.scanning { bluetooth.stopScan() } else { bluetooth.scan() }
                        }.disabled(store.deck == nil)
                        ForEach(bluetooth.devices) { device in
                            Button { bluetooth.connect(device.id) } label: {
                                VStack(alignment: .leading) {
                                    Text(device.name)
                                    Text(String(device.id.uuidString.suffix(8))).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    } else {
                        if let peer = store.pendingPeer {
                            Text("设备身份：\(peer.deviceID.suffix(8))").font(.caption)
                            if !store.paired {
                                Button("确认配对这台设备") { store.confirmPairing() }
                            }
                        }
                        if store.paired {
                            if store.canHandoff {
                                Button("交给小设备继续背") { store.handoffToDevice() }
                            }
                            if store.hasPendingTransfer {
                                Button("继续核对未完成的接力") { store.reconcile() }
                            }
                            if !store.canLearn && !store.hasPendingTransfer {
                                Text("要接回 iPhone，请在小设备上选择交回，并确认接力。")
                            }
                        }
                        Button("断开连接") { bluetooth.disconnect() }
                    }
                }
                Section {
                    Text("本页用于英语词库接力。题库进度保存在这台 iPhone，可在题库页导出。")
                        .foregroundStyle(.secondary)
                    Text("两边都能离线背词；同一份进度每次只在一台设备继续。连接成功不等于接力完成，未确认时会保留锁定状态。")
                    Text("小设备需要安装兼容的背词同步固件。当前版本尚未完成真机蓝牙验证。")
                        .foregroundStyle(.secondary)
                    Text("第一次接力前，需要用本机导出的初始化包配置空白小设备。普通出厂固件或独立导入的进度不能直接配对接力。")
                        .foregroundStyle(.secondary)
                }
            }.navigationTitle("同步")
        }
    }
}

struct RecordsDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json,.zip] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct RecordsView: View {
    @ObservedObject var store: StudyStore
    @Binding var importing: Bool
    @ObservedObject var effectiveTime: EffectiveStudyTimeStore
    @State private var exporting = false
    @State private var exportDocument: RecordsDocument?
    @State private var exportName = "背词记录"
    @State private var exportType: UTType = .json
    @State private var temporaryExport: URL?
    @State private var showingSync = false
    @State private var effectiveExportActive = false
    @State private var effectiveExportError: String?
    @AppStorage("studyHapticsEnabled") private var hapticsEnabled = true

    var body: some View {
        List {
            Section {
                EffectiveStudyTimeSummary(store: effectiveTime, allowDateSelection: true)
                Button("导出有效学习时间", systemImage: "square.and.arrow.up") {
                    do {
                        exportDocument = RecordsDocument(data: try effectiveTime.exportData())
                        exportName = "有效学习时间"
                        exportType = .json
                        effectiveExportActive = true
                        exporting = true
                    } catch { effectiveExportError = error.localizedDescription }
                }.disabled(effectiveTime.blocked)
                Text("单独导出各科有效时间，不修改单词档案或已有学习记录。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("偏好") {
                Toggle("轻微震动反馈", isOn: $hapticsEnabled)
                LabeledContent("版本", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—")
            }
            Section("复习优化") {
                Toggle("保守减轮（实验）", isOn: Binding(get: { store.analysis?.conservativeEnabled ?? true },
                                              set: { store.setConservativeEnabled($0) }))
                    .disabled(!store.canLearn)
                LabeledContent("累计减少重复", value: "\(store.analysis?.savedRepetitions ?? 0) 次")
                Text("上次答错或没背全后，累计 3 次合格全会；每次至少隔开 3 个不同词，其中一次至少 7 个。短间隔不计次数，答错恢复七轮，跨天复习保留。是否能省时且记得住，仍需后续记录检验。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("双 FSRS 后台比较") {
                LabeledContent("记录的评分", value: "\(store.shadowReport?.rows.count ?? 0) 次")
                Text(store.shadowStatus).font(.footnote).foregroundStyle(.secondary)
                if let report=store.shadowReport,report.comparableCount>0 {
                    LabeledContent("首答影子 Brier",value:report.firstAnswerScore.brier.map { String(format:"%.3f",$0) } ?? "—")
                    LabeledContent("全评分影子 Brier",value:report.allRatingsScore.brier.map { String(format:"%.3f",$0) } ?? "—")
                }
                Text("一个只按每日首答更新，另一个读取全部真实评分；两者用同一批延迟首答比较。只隔午夜、撤销重答或提前看过答案的记录不计入评分。Brier 越小表示这些样本上预测误差越小，不代表已证明更省时。")
                    .font(.footnote).foregroundStyle(.secondary)
                Text("单词原有的真实经过时间和前台时间采用旧口径，与新的 1 分钟无操作暂停规则不同；原记录继续保留。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("学习记录") {
                LabeledContent("单词前台时间（旧口径）",value:String(format:"%.1f 分钟",(store.timing?.latestPoint?.foregroundMs ?? 0)/60_000))
                LabeledContent("词库", value: "25,644 词")
                LabeledContent("累计事件", value: "\(store.info.log_records) 条")
                LabeledContent("归档日志",value:"\(store.history?.volumes.count ?? 0) 卷")
                LabeledContent("本卷事件",value:"\(store.activeVolumeEvents) / \(store.info.log_capacity)")
                Button("导出完整进度和日志", systemImage: "square.and.arrow.up") {
                    do {
                        let url=try store.exportFullArchive();temporaryExport=url
                        exportDocument=RecordsDocument(data:try Data(contentsOf:url,options:.mappedIfSafe))
                        exportName="背词完整档案";exportType = .zip;exporting=true
                    }
                    catch { store.error = error.localizedDescription }
                }.disabled(!store.hasArchive)
                Text("接近容量时自动保存旧卷并继续新卷。ZIP 包含所有已归档日志、当前进度、选填反馈和逐条事件表；导出不会删除原记录。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("词库与原进度") {
                Button("导入内容包") { importing = true }
                Text("只接收当前版本且校验通过的内容包。已有学习记录不会被再次导入的初始进度覆盖。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            Section("首次设备初始化") {
                Button("设备同步与学习接力", systemImage: "arrow.triangle.2.circlepath") { showingSync = true }
                Button("导出空白小设备初始化包") {
                    do {
                        exportDocument = RecordsDocument(data: try store.exportReceiverProvisioning())
                        exportName = "空白小设备初始化";exportType = .json
                        exporting = true
                    } catch { store.error = error.localizedDescription }
                }.disabled(!store.canLearn)
                Text("用于后续适配的设备固件建立相同接力基线。这个文件不执行刷机，不应用于已有学习进度的设备。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("记录")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingSync) {
            SyncView(store: store, bluetooth: store.bluetooth)
                .safeAreaInset(edge: .top) {
                    HStack { Spacer(); Button("关闭") { showingSync = false } }.padding()
                }
        }
        .fileExporter(isPresented: $exporting, document: exportDocument, contentType: exportType,
                      defaultFilename: "\(exportName)-\(Date().formatted(.iso8601.year().month().day().dateSeparator(.dash)))") { result in
            if case .failure(let error) = result {
                if effectiveExportActive { effectiveExportError = error.localizedDescription }
                else { store.error = error.localizedDescription }
            }
            effectiveExportActive = false
            if let temporaryExport { try? FileManager.default.removeItem(at:temporaryExport);self.temporaryExport=nil }
        }
        .alert("有效学习时间", isPresented: Binding(
            get: { effectiveExportError != nil },
            set: { if !$0 { effectiveExportError = nil } }
        )) {
            Button("知道了", role: .cancel) { effectiveExportError = nil }
        } message: { Text(effectiveExportError ?? "") }
    }
}

struct TaskFeedbackView: View {
    @ObservedObject var store:StudyStore
    let prompt:StudyFeedbackPrompt
    @State private var annoyance = -1
    @State private var fatigue = -1
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Text("本次感受（选填）").font(.headline)
            Text("0 表示没有，10 表示非常强烈；不填不会影响学习。").font(.footnote).foregroundStyle(.secondary)
            Picker("烦躁",selection:$annoyance) {
                Text("未填写").tag(-1)
                ForEach(0...10,id:\.self) { Text("\($0)").tag($0) }
            }
            Picker("疲劳",selection:$fatigue) {
                Text("未填写").tag(-1)
                ForEach(0...10,id:\.self) { Text("\($0)").tag($0) }
            }
            HStack {
                Button("保存反馈") { store.saveTaskFeedback(annoyance:annoyance<0 ? nil:annoyance,fatigue:fatigue<0 ? nil:fatigue) }
                    .buttonStyle(.bordered).disabled(annoyance<0 && fatigue<0)
                Button("跳过") { store.skipTaskFeedback() }.buttonStyle(.borderless)
            }
        }
    }
}

