import AVFoundation
import CoreLocation
import SwiftUI

/// Runs a walk: tracks location, downloads nearby streets, and announces intersections ahead.
@MainActor
final class WalkSession: NSObject, ObservableObject {
    @Published var isWalking = false
    @Published var status = "Ready. Press Start Walking."
    @Published var lastAnnouncement = ""
    @Published var currentStreet: String?
    @Published var debugText = ""

    var alertDistance = 100 * Geo.metersPerFoot   // first alert at 100 feet
    let aheadCone = 35.0                         // degrees either side of walking direction
    let fetchRadius = 700
    let refetchAfter = 300.0

    var store: AreaStore?
    var log: WalkLog?

    // Directions to a saved place.
    @Published private(set) var route: Route?
    private var stepIndex = 0
    private var stepAnnounced = false
    private(set) var routeAlong = 0.0
    private var offCount = 0
    private var lastReroute = Date.distantPast
    private var routeBox: (s: Double, w: Double, n: Double, e: Double)?
    private var planning = false
    var savedAreaIDs: [UUID]?   // which saved areas the current intersections came from
    private let manager = CLLocationManager()
    private let speech = AVSpeechSynthesizer()
    let traffic = TrafficListener()
    var area = OSMArea()
    var intersections: [Intersection] = []
    var fetchCenter: CLLocationCoordinate2D?
    private var fetching = false
    private var warnedFetch = false
    var announced = Set<Int64>()
    var rails: [RailCrossing] = []
    // Driveways, bus stops and crosswalk lines along the way (StreetFeatures.swift).
    var driveways: [Driveway] = []
    var busStops: [BusStop] = []
    var crossingLines: [CrossingLine] = []
    var announcedDrives = Set<Int64>()
    var announcedStops = Set<Int64>()
    var veer = VeerState()
    private var announcedRails = Set<Int64>()
    private(set) var location: CLLocation?
    var heading: Double?
    private var headingTime = Date.distantPast
    var compass: Double?
    private var trackPoint: CLLocation?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = 2
        manager.activityType = .fitness
        manager.headingFilter = 10
        speech.delegate = self
        traffic.onAlert = { [weak self] text in
            guard let self, self.isWalking, !self.speech.isSpeaking else { return }
            self.say(text)
        }
    }

    func toggle() { isWalking ? stop() : start() }

    func start() {
        guard Legal.accepted else {
            say("Open CornerCue and read the safety notice first.", interrupt: true); return
        }
        manager.requestWhenInUseAuthorization()
        setAudioSession(listening: false)
        if UserDefaults.standard.object(forKey: "listen") as? Bool ?? true {
            Task {
                guard await TrafficListener.requestPermission(), isWalking else { return }
                setAudioSession(listening: true)
                try? await Task.sleep(for: .seconds(0.3))   // let the audio route settle
                guard isWalking else { return }
                traffic.start()
            }
        }
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        manager.pausesLocationUpdatesAutomatically = false
        manager.startUpdatingLocation()
        if CLLocationManager.headingAvailable() { manager.startUpdatingHeading() }
        isWalking = true
        announced.removeAll()
        announcedRails.removeAll()
        log?.begin()
        status = "Walking. Finding streets near you."
        say("Started. I'll tell you about intersections ahead.")
    }

    /// After the Speak button used the microphone: restore audio and traffic listening.
    func resumeAudio() {
        let listen = isWalking && (UserDefaults.standard.object(forKey: "listen") as? Bool ?? true) && TrafficListener.permitted
        setAudioSession(listening: listen)
        if listen { traffic.start() }
    }

    /// Current street and the nearest corner in the direction you face.
    func whereAmI() {
        var text = currentStreet.map { "You are on \($0)." } ?? "I don't know which street you're on."
        if let loc = location, let h = heading ?? compass, let (x, d) = nearestAhead(loc, h, maxDistance: 250) {
            let names = Describer.orderedUnique(x.legs.compactMap(\.name).filter { $0 != currentStreet })
            if !names.isEmpty { text += " Next corner: \(Describer.list(names)), \(Geo.feetPhrase(d)) ahead." }
        }
        if let r = route { text += " Heading to \(r.destination.name), \(Router.distancePhrase(max(0, r.length - routeAlong))) to go." }
        say(text, interrupt: true)
    }

    /// Playback only, or play-and-record when the traffic microphone is on.
    /// The phone's own microphone is used; AirPods stay in high-quality playback.
    private func setAudioSession(listening: Bool) {
        let s = AVAudioSession.sharedInstance()
        if listening {
            try? s.setCategory(.playAndRecord, mode: .default,
                               options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers, .defaultToSpeaker, .allowBluetoothA2DP])
        } else {
            try? s.setCategory(.playback, mode: .voicePrompt, options: [.duckOthers, .interruptSpokenAudioAndMixWithOthers])
        }
        try? s.setActive(true)
    }

    func stop() {
        traffic.stop()
        route = nil
        let saved = log?.finish()
        manager.stopUpdatingLocation()
        manager.stopUpdatingHeading()
        manager.allowsBackgroundLocationUpdates = false
        isWalking = false
        if let (w, badges) = saved {
            var text = "Stopped. Walk saved: \(WalkLog.milesPhrase(w.miles)) in \(WalkLog.durationPhrase(w.duration))."
            if !badges.isEmpty { text += " New badge\(badges.count > 1 ? "s" : ""): \(Describer.list(badges.map(\.title)))! Share from My Walks." }
            status = "Walk saved: \(WalkLog.milesPhrase(w.miles))."
            lastAnnouncement = text
            say(text, interrupt: true)
        } else {
            status = "Stopped."
            say("Stopped.", interrupt: true)
        }
    }

    func repeatLast() {
        say(lastAnnouncement.isEmpty ? "Nothing announced yet." : lastAnnouncement, interrupt: true)
    }

    /// Describe the nearest intersection ahead, at any distance up to 250 meters.
    func whatsAhead() {
        guard let loc = location, let h = heading ?? compass else {
            say("I don't know your position or direction yet. Start walking.", interrupt: true)
            return
        }
        let x = nearestAhead(loc, h, maxDistance: 250)
        if let (r, rd) = nearestRail(loc, h, maxDistance: 250), rd < (x?.1 ?? .infinity) {
            announceRail(r, rd, h)
        } else if let (x, d) = x {
            announce(x, d, h)
        } else {
            say(intersections.isEmpty ? "No street data yet." : "No intersection ahead within 800 feet.")
        }
    }

    // MARK: - Core loop

    private func update(_ loc: CLLocation) {
        location = loc
        defer {
            if trackPoint == nil || Geo.distance(trackPoint!.coordinate, loc.coordinate) >= 8 { trackPoint = loc }
        }
        if loc.speed >= 0.4, loc.course >= 0, loc.courseAccuracy >= 0, loc.courseAccuracy < 40 {
            heading = loc.course
            headingTime = Date()
        } else if let p = trackPoint, Geo.distance(p.coordinate, loc.coordinate) >= 8 {
            // No course from GPS: use the direction of the last 8+ meters of movement.
            heading = Geo.bearing(p.coordinate, loc.coordinate)
            headingTime = Date()
        } else if Date().timeIntervalSince(headingTime) > 15 {
            heading = nil   // stale walking direction; fall back to compass
        }

        let inRouteArea = route != nil && routeBox.map { b in
            (b.s...b.n).contains(loc.coordinate.latitude) && (b.w...b.e).contains(loc.coordinate.longitude) } == true
        if !inRouteArea, !planning, fetchCenter == nil || Geo.distance(fetchCenter!, loc.coordinate) > refetchAfter { fetch(around: loc.coordinate) }
        currentStreet = street(at: loc.coordinate)

        guard isWalking, loc.horizontalAccuracy >= 0, loc.horizontalAccuracy <= 50 else { return }
        log?.track(loc)

        // Forget intersections once you've moved well away, so they can be announced again later.
        announced = announced.filter { id in
            guard let x = intersections.first(where: { $0.id == id }) else { return false }
            return Geo.distance(x.coord, loc.coordinate) < 80
        }
        announcedRails = announcedRails.filter { id in
            guard let r = rails.first(where: { $0.id == id }) else { return false }
            return Geo.distance(r.coord, loc.coordinate) < 80
        }

        #if DEBUG
        let near = intersections.map { Geo.distance($0.coord, loc.coordinate) }.min() ?? -1
        debugText = String(format: "%.5f %.5f acc %.0f spd %.1f crs %.0f/%.0f hdg %@ near %.0f m", loc.coordinate.latitude, loc.coordinate.longitude,
                           loc.horizontalAccuracy, loc.speed, loc.course, loc.courseAccuracy, (heading ?? compass).map { String(Int($0)) } ?? "nil", near)
        #endif
        guard let h = heading ?? compass else { return }
        if checkVeer(loc) { return }
        let reach = alertDistance + max(5, loc.horizontalAccuracy / 2)
        if route != nil, navigate(loc, h, reach: reach) { return }
        if let (r, d) = nearestRail(loc, h, maxDistance: reach), !announcedRails.contains(r.id) {
            announcedRails.insert(r.id)
            var text = r.describe(distance: d)
            // A corner just past the tracks: say both together so one doesn't cut off the other.
            if let (x, xd) = nearestAhead(loc, h, maxDistance: reach + 30), !announced.contains(x.id) {
                announced.insert(x.id)
                text += " Then " + Describer.describe(x, distance: xd, heading: h, currentStreet: currentStreet)
            }
            cue(.railroad, text: text, at: r.coord, distance: d, heading: h)
            return
        }
        if route == nil, let (x, d) = nearestAhead(loc, h, maxDistance: reach),
           !announced.contains(x.id) {
            announced.insert(x.id)
            announce(x, d, h)
            return
        }
        alongTheWay(loc, h)
    }

    /// Nearest intersection ahead along your path. Returns the distance along your path.
    /// Allows a sideways offset because you're on a sidewalk and GPS drifts.
    func nearestAhead(_ loc: CLLocation, _ h: Double, maxDistance: Double) -> (Intersection, Double)? {
        let sideways = max(25, min(40, loc.horizontalAccuracy * 1.5))
        var best: (Intersection, Double)?
        for x in intersections {
            let d = Geo.distance(loc.coordinate, x.coord)
            guard d <= maxDistance + sideways else { continue }
            let rel = Geo.delta(h, Geo.bearing(loc.coordinate, x.coord)) * .pi / 180
            let along = d * cos(rel), cross = abs(d * sin(rel))
            guard along > 3, along <= maxDistance, cross <= sideways else { continue }
            if best == nil || along < best!.1 { best = (x, along) }
        }
        return best
    }

    /// Nearest rail crossing ahead along your path, same rules as intersections.
    private func nearestRail(_ loc: CLLocation, _ h: Double, maxDistance: Double) -> (RailCrossing, Double)? {
        let sideways = max(25, min(40, loc.horizontalAccuracy * 1.5))
        var best: (RailCrossing, Double)?
        for r in rails {
            let d = Geo.distance(loc.coordinate, r.coord)
            guard d <= maxDistance + sideways else { continue }
            let rel = Geo.delta(h, Geo.bearing(loc.coordinate, r.coord)) * .pi / 180
            let along = d * cos(rel), cross = abs(d * sin(rel))
            guard along > 3, along <= maxDistance, cross <= sideways else { continue }
            if best == nil || along < best!.1 { best = (r, along) }
        }
        return best
    }

    private func announceRail(_ r: RailCrossing, _ d: Double, _ h: Double) {
        cue(.railroad, text: r.describe(distance: d), at: r.coord, distance: d, heading: h)
    }

    private func announce(_ x: Intersection, _ d: Double, _ h: Double) {
        cue(Cues.Pattern.of(x), text: Describer.describe(x, distance: d, heading: h, currentStreet: currentStreet),
            at: x.coord, distance: d, heading: h)
    }

    /// Vibration pattern, then direction chime, then speech.
    func cue(_ pattern: Cues.Pattern?, text: String, then instruction: String? = nil, at coord: CLLocationCoordinate2D, distance d: Double, heading h: Double) {
        let full = [text, traffic.summary(), instruction].compactMap { $0 }.joined(separator: " ")   // turn instruction last
        lastAnnouncement = full
        traffic.muted = true   // don't hear our own buzz, chime or voice
        let defaults = UserDefaults.standard
        var delay = 0.0
        if let pattern, pattern != .railroad { log?.countCorner() }
        if defaults.object(forKey: "vibration") as? Bool ?? true, let pattern {
            Cues.shared.vibrate(pattern)
            delay = Cues.shared.duration(pattern)
        }
        if defaults.object(forKey: "chime") as? Bool ?? true, let loc = location {
            let azimuth = Geo.delta(h, Geo.bearing(loc.coordinate, coord))
            Cues.shared.chime(azimuth: azimuth, distance: d)
            delay = max(delay, 0.6)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.say(full) }
    }

    private func street(at c: CLLocationCoordinate2D) -> String? {
        var best: (String, Double)?
        for w in area.ways {
            guard let name = w.name else { continue }
            for i in 1..<max(1, w.nodeIDs.count) {
                guard let a = area.nodes[w.nodeIDs[i - 1]]?.coord, let b = area.nodes[w.nodeIDs[i]]?.coord else { continue }
                let d = Geo.distanceToSegment(c, a, b)
                if d < 30, best == nil || d < best!.1 { best = (name, d) }
            }
        }
        return best?.0
    }

    private func fetch(around c: CLLocationCoordinate2D) {
        guard !fetching else { return }
        // Saved areas first: no network needed.
        if let store, let saved = store.area(covering: c) {
            fetchCenter = c
            let ids = store.areas.map(\.id)
            if savedAreaIDs != ids {
                area = store.mergedArea()
                intersections = IntersectionBuilder.build(area)
                rails = RailCrossing.find(in: area); loadFeatures(area)
                routeBox = nil
                savedAreaIDs = ids
            }
            status = saved.isAuto ? "Walking. Using streets cached on this phone." : "Walking. Using saved area \(saved.name)."
            return
        }
        savedAreaIDs = nil
        fetching = true
        Task {
            defer { fetching = false }
            do {
                var a: OSMArea
                #if DEBUG
                let testFile = UserDefaults.standard.string(forKey: "osmFile")   // test data, launch arg -osmFile
                #else
                let testFile: String? = nil
                #endif
                if let testFile {
                    a = try OSMService.parse(Data(contentsOf: URL(fileURLWithPath: testFile)))
                } else {
                    let raw = try await OSMService.fetchRaw(around: c, radius: fetchRadius, timeout: 60)
                    a = try OSMService.parse(raw)
                    store?.cacheVisited(raw, center: c, radius: Double(fetchRadius),
                                        name: currentStreet.map { "Near \($0)" } ?? "Visited area")
                }
                area = a
                intersections = IntersectionBuilder.build(a)
                rails = RailCrossing.find(in: a); loadFeatures(a)
                fetchCenter = c
                routeBox = nil
                status = "Walking. \(intersections.count) intersections loaded nearby."
                if let loc = location { update(loc) }
            } catch {
                status = "Map server busy. Retrying in 15 seconds."
                if fetchCenter == nil && !warnedFetch { warnedFetch = true; say("Map data is slow to load. I'll keep trying.") }
                try? await Task.sleep(for: .seconds(15))
                fetching = false
                if isWalking, let loc = location { fetch(around: loc.coordinate) }
            }
        }
    }

    var isSpeaking: Bool { speech.isSpeaking }

    /// Speaks. Button presses interrupt; automatic announcements wait their turn.
    func say(_ text: String, interrupt: Bool = false) {
        #if DEBUG
        NSLog("SAY: %@", text)
        #endif
        let u = AVSpeechUtterance(string: text)
        u.rate = AVSpeechUtteranceDefaultSpeechRate
        u.prefersAssistiveTechnologySettings = true
        if interrupt, speech.isSpeaking { speech.stopSpeaking(at: .word) }
        speech.speak(u)
    }
}

extension WalkSession: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart u: AVSpeechUtterance) {
        Task { @MainActor in self.traffic.muted = true }
    }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        Task { @MainActor in try? await Task.sleep(for: .seconds(0.5)); if !self.speech.isSpeaking { self.traffic.muted = false } }
    }
    nonisolated func speechSynthesizer(_ s: AVSpeechSynthesizer, didCancel u: AVSpeechUtterance) {
        Task { @MainActor in if !self.speech.isSpeaking { self.traffic.muted = false } }
    }
}

extension WalkSession: CLLocationManagerDelegate {
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        Task { @MainActor in self.update(loc) }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        let h = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        Task { @MainActor in self.compass = h }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let s = manager.authorizationStatus
        Task { @MainActor in
            if s == .denied || s == .restricted {
                self.status = "Location access is off. Turn it on in Settings, Privacy, Location Services, CornerCue."
                self.say(self.status)
            }
        }
    }
}

// MARK: - Directions to saved places

extension WalkSession {
    /// Plans a route to a place and guides you there corner by corner.
    func navigate(to place: Place) {
        if !isWalking { start() }
        route = nil
        status = "Finding a route to \(place.name)."
        say("Finding a route to \(place.name).", interrupt: true)
        Task { await planRoute(to: place, announce: true) }
    }

    func stopDirections() {
        guard let r = route else { say("No directions running.", interrupt: true); return }
        route = nil
        status = "Walking. Directions stopped."
        say("Directions to \(r.destination.name) stopped. Corner announcements continue.", interrupt: true)
    }

    /// Distance left and the next instruction.
    func routeStatus() {
        guard let r = route else { say("No directions running. Say take me home, or choose a place.", interrupt: true); return }
        var text = "\(Router.distancePhrase(max(0, r.length - routeAlong))) to \(r.destination.name)."
        if stepIndex < r.steps.count {
            let st = r.steps[stepIndex]
            text += st.isArrival ? " " + st.instruction
                : " Next, in \(Geo.feetPhrase(max(0, st.along - routeAlong))): \(st.instruction)"
        }
        say(text, interrupt: true)
    }

    /// Waits up to 20 seconds for a usable position.
    func waitForLocation() async -> CLLocation? {
        for _ in 0..<40 {
            if let l = location, l.horizontalAccuracy >= 0, l.horizontalAccuracy <= 50, Date().timeIntervalSince(l.timestamp) < 30 { return l }
            try? await Task.sleep(for: .seconds(0.5))
        }
        return location
    }

    private func planRoute(to place: Place, announce: Bool) async {
        guard !planning else { return }
        planning = true
        defer { planning = false }
        guard let loc = await waitForLocation() else {
            say("I can't find your location yet. Try again in a moment.")
            status = "No location."
            return
        }
        let from = loc.coordinate, to = place.coord
        if Geo.distance(from, to) > 5000 {
            say("\(place.name) is more than 3 miles away. CornerCue gives walking directions up to 3 miles.")
            status = "Too far for walking directions."
            return
        }
        // Map data for the whole trip: saved or cached areas if they cover both ends, else download a box.
        let pad = 0.004   // about 450 meters
        let box = (s: min(from.latitude, to.latitude) - pad, w: min(from.longitude, to.longitude) - pad,
                   n: max(from.latitude, to.latitude) + pad, e: max(from.longitude, to.longitude) + pad)
        var a: OSMArea?
        if let store, store.area(covering: from) != nil, store.area(covering: to) != nil {
            a = store.mergedArea()
        } else if let bc = routeBox, route != nil || planning,
                  (bc.s...bc.n).contains(from.latitude), (bc.w...bc.e).contains(from.longitude),
                  (bc.s...bc.n).contains(to.latitude), (bc.w...bc.e).contains(to.longitude) {
            a = area   // rerouting inside the area we already have
        } else {
            #if DEBUG
            if let f = UserDefaults.standard.string(forKey: "osmFile") { a = try? OSMService.parse(Data(contentsOf: URL(fileURLWithPath: f))) }
            #endif
            for wait in [0, 10, 20] where a == nil {
                if wait > 0 {
                    say("Map server is busy. Trying again.")
                    try? await Task.sleep(for: .seconds(Double(wait)))
                }
                if let raw = try? await OSMService.fetchRaw(south: box.s, west: box.w, north: box.n, east: box.e, timeout: 120),
                   let parsed = try? OSMService.parse(raw) {
                    a = parsed
                    // Keep it for next time, as a circle that fits inside the box.
                    let mid = CLLocationCoordinate2D(latitude: (box.s + box.n) / 2, longitude: (box.w + box.e) / 2)
                    let half = min(Geo.distance(mid, .init(latitude: box.n, longitude: mid.longitude)),
                                   Geo.distance(mid, .init(latitude: mid.latitude, longitude: box.e)))
                    store?.cacheVisited(raw, center: mid, radius: half, name: "Route to \(place.name)")
                }
            }
        }
        guard let a else {
            say("I couldn't download the map for this route. Check your internet connection and try again.")
            status = "Map download failed."
            return
        }
        guard isWalking else { return }
        area = a
        intersections = IntersectionBuilder.build(a)
        rails = RailCrossing.find(in: a); loadFeatures(a)
        savedAreaIDs = nil
        routeBox = box
        fetchCenter = from
        guard let r = Router.plan(area: a, intersections: intersections, from: from, to: to,
                                  destination: place, style: RouteStyle.current) else {
            say("I couldn't find a walking route to \(place.name) on the map.")
            status = "No route found."
            return
        }
        route = r
        stepIndex = 0
        stepAnnounced = false
        routeAlong = 0
        offCount = 0
        announced.removeAll()
        status = "Directions to \(place.name): \(Router.distancePhrase(r.length))."
        var text = announce ? "Route to \(place.name), \(Router.distancePhrase(r.length))."
                            : "New route, \(Router.distancePhrase(r.length))."
        text += " Head \(Router.cardinal(r.firstBearing)) on \(r.firstStreet)."
        if let h = heading ?? compass {
            let rel = Geo.delta(h, r.firstBearing)
            text += abs(rel) < 30 ? " That's straight ahead." : abs(rel) > 150 ? " That's behind you."
                : " That's to your \(rel < 0 ? "left" : "right")."
        }
        lastAnnouncement = text
        say(text)
    }

    /// Route guidance for one location update. Returns true if it spoke.
    func navigate(_ loc: CLLocation, _ h: Double, reach: Double) -> Bool {
        guard let r = route else { return false }
        let (off, along) = r.progress(loc.coordinate, near: routeAlong)
        if off > max(35, loc.horizontalAccuracy * 1.5) {
            offCount += 1
            if offCount >= 3, Date().timeIntervalSince(lastReroute) > 20, !planning {
                lastReroute = Date()
                offCount = 0
                say("Off route. Finding a new way to \(r.destination.name).")
                Task { await planRoute(to: r.destination, announce: false) }
                return true
            }
            return false
        }
        offCount = 0
        routeAlong = along

        // Arrived.
        if r.length - along <= 12 || Geo.distance(loc.coordinate, r.destination.coord) <= 15 {
            let last = r.steps.last?.instruction ?? ""
            let text = "You have arrived. \(last)"
            route = nil
            log?.setDestination(r.destination.name)
            status = "Arrived at \(r.destination.name)."
            lastAnnouncement = text
            Cues.shared.vibrate(.stopSign)
            say(text)
            return true
        }

        while stepIndex < r.steps.count, !r.steps[stepIndex].isArrival, r.steps[stepIndex].along < along - 8 {
            stepIndex += 1
            stepAnnounced = false
        }
        guard stepIndex < r.steps.count, !stepAnnounced else { return false }
        let st = r.steps[stepIndex]
        let d = st.along - along
        guard d <= reach else { return false }
        stepAnnounced = true
        var pattern: Cues.Pattern?
        var text: String
        var instruction: String?
        if let xid = st.intersectionID, let x = intersections.first(where: { $0.id == xid }) {
            announced.insert(xid)
            pattern = .of(x)
            text = Describer.describe(x, distance: d, heading: h, currentStreet: currentStreet)
            instruction = st.instruction
        } else if st.isArrival {
            text = "\(r.destination.name) in \(Geo.feetPhrase(d)). \(st.instruction)"
        } else {
            let first = st.instruction.prefix(1).lowercased() + st.instruction.dropFirst()
            text = "In \(Geo.feetPhrase(d)), \(first)"
        }
        cue(pattern, text: text, then: instruction, at: st.coord, distance: d, heading: h)
        return true
    }
}
