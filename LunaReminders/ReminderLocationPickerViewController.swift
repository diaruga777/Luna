import CoreLocation
import MapKit
import UIKit

final class ReminderLocationPickerViewController: UIViewController {
    private enum LocationRequest { case idle, permission, fix }

    private let searchBar = UISearchBar()
    private let map = MKMapView()
    private let results = UITableView(frame: .zero, style: .plain)
    private let marker = MKPointAnnotation()
    private let locationManager = CLLocationManager()
    private let currentLocationButton = UIButton(configuration: .tinted())
    private let selectedLabel = UILabel()
    private let radius: Double
    private let onSelect: (ReminderPlace) -> Void
    private var place: ReminderPlace?
    private var matches: [MKMapItem] = []
    private var activeSearch: MKLocalSearch?
    private var locationRequest = LocationRequest.idle
    private lazy var mapResultsHeight = map.heightAnchor.constraint(equalTo: results.heightAnchor, multiplier: 0.8)

    init(place: ReminderPlace?, radius: Double, onSelect: @escaping (ReminderPlace) -> Void) {
        self.place = place
        self.radius = radius
        self.onSelect = onSelect
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("Use init(place:radius:onSelect:)") }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "Location")
        view.backgroundColor = RemindersStyle.paper
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: String(localized: "Use Location"), primaryAction: UIAction { [weak self] _ in
                guard let self, let place else { return }
                onSelect(place)
                navigationController?.popViewController(animated: true)
            })
        navigationItem.rightBarButtonItem?.accessibilityIdentifier = "use-reminder-location"

        searchBar.delegate = self
        searchBar.placeholder = String(localized: "Address or place")
        searchBar.searchTextField.accessibilityIdentifier = "reminder-location-search"
        searchBar.searchBarStyle = .minimal
        map.delegate = self
        map.isPitchEnabled = false
        map.isRotateEnabled = false

        let crosshair = UIImageView(image: UIImage(systemName: "plus.circle.fill"))
        crosshair.tintColor = RemindersStyle.accent
        crosshair.backgroundColor = RemindersStyle.surface
        crosshair.layer.cornerRadius = 10
        crosshair.isAccessibilityElement = false
        crosshair.translatesAutoresizingMaskIntoConstraints = false
        map.addSubview(crosshair)

        results.dataSource = self
        results.delegate = self
        results.backgroundColor = RemindersStyle.surface
        results.accessibilityIdentifier = "reminder-location-results"
        results.isHidden = true

        var dropPin = UIButton.Configuration.tinted()
        dropPin.title = String(localized: "Drop Pin")
        dropPin.image = UIImage(systemName: "mappin")
        dropPin.imagePadding = 6
        let pinButton = UIButton(configuration: dropPin, primaryAction: UIAction { [weak self] _ in
            guard let self else { return }
            choose(ReminderPlace(address: String(localized: "Dropped Pin"), coordinate: map.centerCoordinate))
        })
        pinButton.accessibilityIdentifier = "drop-reminder-pin"
        pinButton.accessibilityHint = String(localized: "Places the reminder pin at the centre of the map")

        currentLocationButton.configuration?.title = String(localized: "Current Location")
        currentLocationButton.configuration?.image = UIImage(systemName: "location")
        currentLocationButton.configuration?.imagePadding = 6
        currentLocationButton.accessibilityIdentifier = "current-reminder-location"
        currentLocationButton.addAction(UIAction { [weak self] _ in self?.requestCurrentLocation() }, for: .touchUpInside)
        let buttons = UIStackView(arrangedSubviews: [pinButton, currentLocationButton])
        buttons.distribution = .fillEqually
        buttons.spacing = 8
        buttons.heightAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true

        selectedLabel.font = .preferredFont(forTextStyle: .subheadline)
        selectedLabel.adjustsFontForContentSizeCategory = true
        selectedLabel.textColor = .secondaryLabel
        selectedLabel.numberOfLines = 2
        selectedLabel.accessibilityIdentifier = "selected-reminder-location"
        let footer = UIStackView(arrangedSubviews: [selectedLabel, buttons])
        footer.axis = .vertical
        footer.spacing = 8
        footer.layoutMargins = UIEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        footer.isLayoutMarginsRelativeArrangement = true

        let stack = UIStackView(arrangedSubviews: [searchBar, map, results, footer])
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: safe.topAnchor),
            stack.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: view.keyboardLayoutGuide.topAnchor),
            crosshair.centerXAnchor.constraint(equalTo: map.centerXAnchor),
            crosshair.centerYAnchor.constraint(equalTo: map.centerYAnchor),
            crosshair.widthAnchor.constraint(equalToConstant: 20),
            crosshair.heightAnchor.constraint(equalToConstant: 20)
        ])

        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
        if let place { display(place) }
        else { updateSelection() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        guard isMovingFromParent || navigationController?.isBeingDismissed == true else { return }
        cancelSearch()
        finishLocationRequest()
    }

    private func choose(_ selection: ReminderPlace) {
        finishLocationRequest()
        guard CLLocationCoordinate2DIsValid(selection.coordinate) else {
            presentReminderError(ReminderProblem.placeNotFound)
            return
        }
        cancelSearch()
        searchBar.text = nil
        searchBar.resignFirstResponder()
        showResults(false)
        display(selection)
    }

    private func display(_ selection: ReminderPlace) {
        place = selection
        map.removeAnnotation(marker)
        map.removeOverlays(map.overlays)
        marker.coordinate = selection.coordinate
        marker.title = selection.address
        map.addAnnotation(marker)
        if radius > 0 { map.addOverlay(MKCircle(center: selection.coordinate, radius: radius)) }
        let span = max(1200, radius * 3)
        map.setRegion(MKCoordinateRegion(center: selection.coordinate, latitudinalMeters: span,
                                        longitudinalMeters: span), animated: view.window != nil)
        updateSelection()
    }

    private func updateSelection() {
        selectedLabel.text = place?.address
        selectedLabel.isHidden = place == nil
        navigationItem.rightBarButtonItem?.isEnabled = place != nil && results.isHidden
    }

    private func showResults(_ visible: Bool) {
        results.isHidden = !visible
        mapResultsHeight.isActive = visible
        updateSelection()
    }

    private func cancelSearch() {
        activeSearch?.cancel()
        activeSearch = nil
    }

    private func requestCurrentLocation() {
        guard locationRequest == .idle else { return }
        currentLocationButton.configuration?.showsActivityIndicator = true
        currentLocationButton.isEnabled = false
        locationRequest = .permission
        if locationManager.authorizationStatus == .notDetermined {
            locationManager.requestWhenInUseAuthorization()
        } else {
            locationManagerDidChangeAuthorization(locationManager)
        }
    }

    private func finishLocationRequest() {
        locationRequest = .idle
        locationManager.stopUpdatingLocation()
        currentLocationButton.configuration?.showsActivityIndicator = false
        currentLocationButton.isEnabled = true
    }

    private func showLocationUnavailable() {
        let alert = UIAlertController(title: String(localized: "Current Location Unavailable"),
                                      message: String(localized: "You can search for a place or drop a pin on the map."),
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default))
        present(alert, animated: true)
    }
}

extension ReminderLocationPickerViewController: UISearchBarDelegate, UITableViewDataSource, UITableViewDelegate {
    func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
        cancelSearch()
        showResults(false)
    }

    func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
        let query = searchBar.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !query.isEmpty else { return }
        searchBar.resignFirstResponder()
        finishLocationRequest()
        cancelSearch()
        matches = []
        results.reloadData()
        results.backgroundView = UIContentUnavailableView(configuration: .loading())
        showResults(true)

        let request = MKLocalSearch.Request(naturalLanguageQuery: query, region: map.region)
        let search = MKLocalSearch(request: request)
        activeSearch = search
        Task { [weak self] in
            let response = try? await search.start()
            guard let self, activeSearch === search else { return }
            activeSearch = nil
            matches = response?.mapItems.filter { CLLocationCoordinate2DIsValid($0.location.coordinate) } ?? []
            if matches.isEmpty {
                var empty = UIContentUnavailableConfiguration.search()
                empty.text = String(localized: "No places found")
                empty.secondaryText = String(localized: "Try a different search or drop a pin.")
                results.backgroundView = UIContentUnavailableView(configuration: empty)
            } else {
                results.backgroundView = nil
            }
            results.reloadData()
        }
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int { matches.count }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let item = matches[indexPath.row]
        let cell = tableView.dequeueReusableCell(withIdentifier: "place")
            ?? UITableViewCell(style: .default, reuseIdentifier: "place")
        var content = UIListContentConfiguration.subtitleCell()
        content.text = Self.name(for: item)
        content.secondaryText = item.address?.fullAddress
        content.image = UIImage(systemName: "mappin.and.ellipse")
        cell.contentConfiguration = content
        cell.accessoryType = .disclosureIndicator
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        let item = matches[indexPath.row]
        choose(ReminderPlace(address: Self.name(for: item), coordinate: item.location.coordinate))
    }

    private static func name(for item: MKMapItem) -> String {
        item.name ?? item.address?.shortAddress ?? item.address?.fullAddress ?? String(localized: "Selected Location")
    }
}

extension ReminderLocationPickerViewController: MKMapViewDelegate, CLLocationManagerDelegate {
    func mapView(_ mapView: MKMapView, rendererFor overlay: any MKOverlay) -> MKOverlayRenderer {
        guard let circle = overlay as? MKCircle else { return MKOverlayRenderer(overlay: overlay) }
        let renderer = MKCircleRenderer(circle: circle)
        renderer.fillColor = RemindersStyle.accent.withAlphaComponent(0.13)
        renderer.strokeColor = RemindersStyle.accent.withAlphaComponent(0.7)
        renderer.lineWidth = 1.5
        return renderer
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard locationRequest == .permission else { return }
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            locationRequest = .fix
            manager.requestLocation()
        case .notDetermined:
            break
        default:
            finishLocationRequest()
            showLocationUnavailable()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard locationRequest == .fix else { return }
        guard let location = locations.last else {
            finishLocationRequest()
            showLocationUnavailable()
            return
        }
        choose(ReminderPlace(address: String(localized: "Current Location"), coordinate: location.coordinate))
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard locationRequest == .fix else { return }
        finishLocationRequest()
        showLocationUnavailable()
    }
}
