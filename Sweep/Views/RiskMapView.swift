import MapKit
import SwiftUI

/// A request to move the map so a coordinate sits under the centre pin.
struct MapFocus: Equatable {
    var coordinate: CLLocationCoordinate2D
    var id = UUID()

    static func == (a: MapFocus, b: MapFocus) -> Bool { a.id == b.id }
}

/// The parking map, on MapKit's own view.
///
/// Every block side of one risk level is a single `MKMultiPolyline`, so the whole city is six
/// overlays that MapKit draws in tiles off the main thread, instead of a thousand separate lines.
struct RiskMapView: UIViewRepresentable {
    var focus: MapFocus?
    var car: CLLocationCoordinate2D?
    /// The block side to pick out in blue.
    var highlight: [CLLocationCoordinate2D]?
    var showsPin: Bool
    /// Height of the info panel covering the bottom of the map.
    var bottomInset: CGFloat
    var showRisk: Bool
    /// 0 street cleaning, then RiskLayer's other ticket types.
    var kind: Int
    /// Show all-year figures instead of the current season's.
    var allYear: Bool
    var dark: Bool
    /// The region, centred on the pin; true once the map has stopped moving.
    var onMove: (MKCoordinateRegion, Bool) -> Void
    var onTap: (CLLocationCoordinate2D) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> MapContainer {
        let container = MapContainer()
        let map = container.map
        map.delegate = context.coordinator
        map.showsUserLocation = true
        map.isPitchEnabled = false
        map.pointOfInterestFilter = .includingAll
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        tap.delegate = context.coordinator
        map.addGestureRecognizer(tap)
        // A double tap zooms the map: it must not also count as a tap on a line.
        let doubleTap = UITapGestureRecognizer(target: nil, action: nil)
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delegate = context.coordinator
        map.addGestureRecognizer(doubleTap)
        tap.require(toFail: doubleTap)
        // Tap, then touch and hold to zoom with one finger: the first tap must not open a block either.
        // Only watched, never recognised, so MapKit's own zoom gesture is left alone.
        let touches = TouchTracker(target: nil, action: nil)
        touches.cancelsTouchesInView = false
        touches.delaysTouchesEnded = false
        touches.delegate = context.coordinator
        map.addGestureRecognizer(touches)
        context.coordinator.touches = touches
        context.coordinator.container = container
        container.onFirstLayout = { [weak coordinator = context.coordinator] in coordinator?.firstLayout() }
        container.onPinMoved = { [weak coordinator = context.coordinator] in coordinator?.pinMoved() }
        return container
    }

    func updateUIView(_ container: MapContainer, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        container.pin.isHidden = !showsPin
        container.coveredBottom = bottomInset
        coordinator.syncCar()
        coordinator.syncHighlight()
        coordinator.syncRisk()
        if let focus, focus != coordinator.lastFocus {
            coordinator.lastFocus = focus
            coordinator.focus(on: focus.coordinate, animated: true)
        }
    }

    /// The map with the centre pin on top. The pin's tip marks the middle of the part of the map
    /// that isn't covered by the status bar or the info panel.
    final class MapContainer: UIView {
        let map = MKMapView()
        let pin = UIImageView(image: UIImage(
            systemName: "mappin", withConfiguration: UIImage.SymbolConfiguration(pointSize: 34, weight: .semibold)))
        private let locate: MKUserTrackingButton
        /// Height covered by the info panel, on top of the safe area.
        var coveredBottom: CGFloat = 0 {
            didSet {
                guard coveredBottom != oldValue else { return }
                // Keeps the Maps logo and legal link clear of the panel.
                map.layoutMargins.bottom = coveredBottom
                setNeedsLayout()
            }
        }
        var onFirstLayout: (() -> Void)?
        /// Called when the pin's place on screen changes (the panel's height changed).
        var onPinMoved: (() -> Void)?
        private var laidOut = false
        private var lastPinPoint: CGPoint?

        override init(frame: CGRect) {
            locate = MKUserTrackingButton(mapView: map)
            super.init(frame: frame)
            addSubview(map)
            pin.tintColor = .systemRed
            pin.layer.shadowOpacity = 0.35
            pin.layer.shadowRadius = 2
            pin.layer.shadowOffset = .zero
            pin.isUserInteractionEnabled = false
            pin.isAccessibilityElement = false
            addSubview(pin)
            locate.backgroundColor = .secondarySystemBackground.withAlphaComponent(0.9)
            locate.layer.cornerRadius = 22
            locate.layer.shadowOpacity = 0.2
            locate.layer.shadowRadius = 3
            locate.layer.shadowOffset = .zero
            locate.accessibilityIdentifier = "locate"
            addSubview(locate)
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        /// Where the pin points, in this view's coordinates.
        var pinPoint: CGPoint {
            var visible = bounds.inset(by: safeAreaInsets)
            visible.size.height -= coveredBottom
            return CGPoint(x: visible.midX, y: visible.midY)
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            map.frame = bounds
            pin.sizeToFit()
            pin.center = CGPoint(x: pinPoint.x, y: pinPoint.y - pin.bounds.height / 2)
            locate.frame = CGRect(x: bounds.maxX - safeAreaInsets.right - 56, y: safeAreaInsets.top + 8, width: 44, height: 44)
            if !laidOut, bounds.width > 0 {
                laidOut = true
                lastPinPoint = pinPoint
                onFirstLayout?()
            } else if laidOut, let last = lastPinPoint, abs(last.y - pinPoint.y) + abs(last.x - pinPoint.x) > 0.5 {
                lastPinPoint = pinPoint
                onPinMoved?()
            }
        }

        override func safeAreaInsetsDidChange() {
            super.safeAreaInsetsDidChange()
            setNeedsLayout()
        }
    }

    /// Counts the fingers on the map without ever recognising anything itself.
    final class TouchTracker: UIGestureRecognizer {
        private(set) var active = 0

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { active += touches.count }
        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { lifted(touches.count) }
        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { lifted(touches.count) }
        override func reset() { active = 0 }

        private func lifted(_ count: Int) {
            active = max(0, active - count)
            if active == 0 { state = .failed }
        }
    }

    final class Coordinator: NSObject, MKMapViewDelegate, UIGestureRecognizerDelegate {
        var parent: RiskMapView
        weak var container: MapContainer?
        weak var touches: TouchTracker?
        var lastFocus: MapFocus?
        private var pendingFocus: CLLocationCoordinate2D?
        /// The coordinate last reported as being under the pin.
        private var lastCenter: CLLocationCoordinate2D?
        /// Set while the map is being positioned by code, so half-way states aren't reported.
        private var positioning = false

        private var carAnnotation: MKPointAnnotation?
        private var highlightOverlays: [MKPolyline] = []
        private var highlightKey: [Double] = []

        private struct RiskKey: Equatable { var show: Bool; var kind: Int; var season: Int; var dark: Bool }
        private var riskKey: RiskKey?
        private var riskOverlays: [MKMultiPolyline] = []
        private var riskLevels: [ObjectIdentifier: Int] = [:]
        private var widthScale: CGFloat = 1
        private var linesHidden = false
        /// Prototype: hexagon areas shown in place of the lines when zoomed out.
        private struct AreaKey: Equatable { var risk: RiskKey; var radius: Double }
        private var areaKey: AreaKey?
        private var areaOverlays: [MKMultiPolygon] = []
        private var areaLevels: [ObjectIdentifier: Int] = [:]

        init(_ parent: RiskMapView) { self.parent = parent }

        private var map: MKMapView? { container?.map }

        // MARK: Position

        func firstLayout() {
            let start = pendingFocus ?? lastFocus?.coordinate ?? NYC.defaultCenter
            pendingFocus = nil
            focus(on: start, animated: false)
        }

        /// Moves the map so `coordinate` sits under the pin, about a block and a half across.
        func focus(on coordinate: CLLocationCoordinate2D, animated: Bool) {
            guard let container, let map, container.bounds.width > 0 else {
                pendingFocus = coordinate
                return
            }
            let before = map.camera.copy() as! MKMapCamera
            positioning = true
            map.setRegion(MKCoordinateRegion(center: coordinate, latitudinalMeters: 350, longitudinalMeters: 350), animated: false)
            // Wherever MapKit put it, slide the map so the coordinate ends up exactly under the pin.
            let landed = map.convert(coordinate, toPointTo: container)
            let pin = container.pinPoint
            let middle = map.convert(map.centerCoordinate, toPointTo: container)
            map.setCenter(map.convert(
                CGPoint(x: middle.x + landed.x - pin.x, y: middle.y + landed.y - pin.y), toCoordinateFrom: container), animated: false)
            if animated {
                let target = map.camera.copy() as! MKMapCamera
                map.setCamera(before, animated: false)
                positioning = false
                map.setCamera(target, animated: true)
            } else {
                positioning = false
                report(ended: true)
            }
        }

        /// The pin moved on screen: slide the map so it still points at the same place.
        func pinMoved() {
            guard let container, let map, let kept = lastCenter else { return }
            positioning = true
            let landed = map.convert(kept, toPointTo: container)
            let pin = container.pinPoint
            let middle = map.convert(map.centerCoordinate, toPointTo: container)
            map.setCenter(map.convert(
                CGPoint(x: middle.x + landed.x - pin.x, y: middle.y + landed.y - pin.y), toCoordinateFrom: container), animated: false)
            positioning = false
            report(ended: true)
        }

        private func report(ended: Bool) {
            guard !positioning, let container, let map, container.bounds.width > 0 else { return }
            let region = MKCoordinateRegion(
                center: map.convert(container.pinPoint, toCoordinateFrom: container), span: map.region.span)
            lastCenter = region.center
            let onMove = parent.onMove
            // Next turn of the run loop: this can be called while SwiftUI is still updating the view.
            DispatchQueue.main.async { onMove(region, ended) }
        }

        func mapViewDidChangeVisibleRegion(_ mapView: MKMapView) { report(ended: false) }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            styleLines()
            report(ended: true)
        }

        // MARK: Car and highlighted block

        func syncCar() {
            guard let map else { return }
            if let car = parent.car {
                if let carAnnotation {
                    if carAnnotation.coordinate.latitude != car.latitude || carAnnotation.coordinate.longitude != car.longitude {
                        carAnnotation.coordinate = car
                    }
                } else {
                    let annotation = MKPointAnnotation()
                    annotation.coordinate = car
                    annotation.title = "Your car"
                    carAnnotation = annotation
                    map.addAnnotation(annotation)
                }
            } else if let carAnnotation {
                map.removeAnnotation(carAnnotation)
                self.carAnnotation = nil
            }
        }

        func syncHighlight() {
            guard let map else { return }
            let key = (parent.highlight ?? []).flatMap { [$0.latitude, $0.longitude] }
            guard key != highlightKey else { return }
            highlightKey = key
            map.removeOverlays(highlightOverlays)
            highlightOverlays = []
            guard let line = parent.highlight, line.count >= 2 else { return }
            let casing = MKPolyline(coordinates: line, count: line.count)
            casing.title = "casing"
            let top = MKPolyline(coordinates: line, count: line.count)
            highlightOverlays = [casing, top]
            map.addOverlays(highlightOverlays)   // added last, so above the risk lines
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard annotation === carAnnotation else { return nil }
            let view = MKMarkerAnnotationView(annotation: annotation, reuseIdentifier: nil)
            view.glyphImage = UIImage(systemName: "car.fill")
            view.markerTintColor = .systemBlue
            view.displayPriority = .required
            view.isEnabled = false      // a marker only: tapping it shouldn't blow it up
            return view
        }

        func mapView(_ mapView: MKMapView, didAdd views: [MKAnnotationView]) {
            // The blue dot is only a marker here: tapping it shouldn't expand it.
            for view in views where view.annotation is MKUserLocation { view.isEnabled = false }
        }

        // MARK: Risk lines

        func syncRisk() {
            guard let map else { return }
            let key = RiskKey(show: parent.showRisk, kind: parent.kind, season: parent.allYear ? -1 : Season.of(.now).rawValue, dark: parent.dark)
            guard key != riskKey else { return }
            riskKey = key
            syncAreas()
            map.removeOverlays(riskOverlays)
            riskOverlays = []
            riskLevels = [:]
            guard key.show else { return }
            // Build the six overlays off the main thread; MapKit then draws them in the background too.
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let overlays = RiskLayer.shared.overlays(kind: key.kind, season: Season(rawValue: key.season))
                DispatchQueue.main.async {
                    guard let self, self.riskKey == key, let map = self.map else { return }
                    self.riskOverlays = overlays
                    for (index, overlay) in overlays.enumerated() {
                        // The first overlay is the grey "no data" lines, level -1.
                        self.riskLevels[ObjectIdentifier(overlay)] = index - 1
                        // Under the highlighted block, busier levels above quieter ones.
                        map.insertOverlay(overlay, at: index, level: .aboveRoads)
                    }
                    self.styleLines()
                }
            }
        }

        /// The hexagon areas for the current zoom: none while the block lines are shown.
        private func syncAreas() {
            guard let map, let risk = riskKey else { return }
            let radius = risk.show ? RiskLayer.areaRadius(span: map.region.span.latitudeDelta) : nil
            let key = radius.map { AreaKey(risk: risk, radius: $0) }
            guard key != areaKey else { return }
            areaKey = key
            map.removeOverlays(areaOverlays)
            areaOverlays = []
            areaLevels = [:]
            guard let key else { return }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let overlays = RiskLayer.shared.areaOverlays(
                    kind: key.risk.kind, season: Season(rawValue: key.risk.season), radius: key.radius)
                DispatchQueue.main.async {
                    guard let self, self.areaKey == key, let map = self.map else { return }
                    self.areaOverlays = overlays
                    for (level, overlay) in overlays.enumerated() {
                        self.areaLevels[ObjectIdentifier(overlay)] = level
                        map.insertOverlay(overlay, at: 0, level: .aboveRoads)
                    }
                }
            }
        }

        /// Thinner lines when zoomed out; none at all once the areas take over.
        private func styleLines() {
            guard let map else { return }
            syncAreas()
            let span = map.region.span.latitudeDelta
            let scale: CGFloat = span < 0.016 ? 1 : span < 0.032 ? 0.7 : span < 0.07 ? 0.5 : span < 0.13 ? 0.35 : 0.25
            let hidden = span >= RiskLayer.areaSpan
            widthScale = scale
            linesHidden = hidden
            for overlay in riskOverlays {
                guard let renderer = map.renderer(for: overlay) as? MKMultiPolylineRenderer,
                      let level = riskLevels[ObjectIdentifier(overlay)] else { continue }
                let width = RiskLayer.lineWidth(level: level) * scale
                let alpha: CGFloat = hidden ? 0 : 1
                if renderer.lineWidth != width || renderer.alpha != alpha {
                    renderer.lineWidth = width
                    renderer.alpha = alpha
                    renderer.setNeedsDisplay()
                }
            }
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            if let lines = overlay as? MKMultiPolyline {
                let level = riskLevels[ObjectIdentifier(lines)] ?? 0
                let renderer = MKMultiPolylineRenderer(multiPolyline: lines)
                renderer.strokeColor = UIColor(RiskLayer.color(level: level, dark: parent.dark))
                renderer.lineWidth = RiskLayer.lineWidth(level: level) * widthScale
                renderer.lineCap = .round
                renderer.alpha = linesHidden ? 0 : 1
                return renderer
            }
            if let areas = overlay as? MKMultiPolygon {
                let color = UIColor(RiskLayer.color(level: areaLevels[ObjectIdentifier(areas)] ?? 0, dark: parent.dark))
                let renderer = MKMultiPolygonRenderer(multiPolygon: areas)
                renderer.fillColor = color.withAlphaComponent(0.6)
                renderer.strokeColor = color.withAlphaComponent(0.9)
                renderer.lineWidth = 0.5
                return renderer
            }
            if let line = overlay as? MKPolyline {
                let renderer = MKPolylineRenderer(polyline: line)
                let casing = line.title == "casing"
                renderer.strokeColor = casing ? .white : .systemBlue
                renderer.lineWidth = casing ? 9 : 5
                renderer.lineCap = .round
                return renderer
            }
            return MKOverlayRenderer(overlay: overlay)
        }

        // MARK: Taps

        @objc func tapped(_ recognizer: UITapGestureRecognizer) {
            // A finger still down means this tap was the start of a tap-and-hold zoom.
            guard recognizer.state == .ended, let map, (touches?.active ?? 0) == 0 else { return }
            parent.onTap(map.convert(recognizer.location(in: map), toCoordinateFrom: map))
        }

        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            true
        }
    }
}
