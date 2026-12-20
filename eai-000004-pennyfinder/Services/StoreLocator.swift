import CoreLocation
import Foundation
import MapKit

/// Finds the retailer's stores around a location with MapKit.
enum StoreLocator {
    /// A phone this close to a store's map pin is treated as being at that store. Stores are
    /// large and the pin sits on the building, so the radius covers the parking lot too.
    static let atStoreRadius: CLLocationDistance = 350

    #if DEBUG
    /// Stands in for Apple Maps in the scripted checks: the stores to return for a retailer.
    static var fakeStores: ((Retailer, CLLocation) -> [Store])?
    /// How many store searches have been made (one per retailer per search).
    static var searchCount = 0
    #endif

    static func stores(for retailer: Retailer, near location: CLLocation) async throws -> [Store] {
        #if DEBUG
        searchCount += 1
        if let fakeStores {
            return fakeStores(retailer, location).sorted { $0.location.distance(from: location) < $1.location.distance(from: location) }
        }
        #endif
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = retailer.mapQuery
        request.resultTypes = .pointOfInterest
        request.region = MKCoordinateRegion(
            center: location.coordinate,
            latitudinalMeters: 80_000,
            longitudinalMeters: 80_000
        )
        let response = try await MKLocalSearch(request: request).start()
        var stores: [Store] = []
        for item in response.mapItems {
            guard let name = item.name, name.lowercased().contains(retailer.nameMarker) else { continue }
            // Skip departments that map as separate places (tool rental, pro desk, garden center).
            let lower = name.lowercased()
            if lower.contains("rental") || lower.contains("pro desk") || lower.contains("garden center") { continue }
            let store = makeStore(retailer: retailer, name: name, item: item)
            // Maps sometimes lists one building twice; keep the entry that knows its store number.
            if let index = stores.firstIndex(where: { $0.location.distance(from: store.location) < 200 }) {
                if stores[index].number == nil, store.number != nil { stores[index] = store }
            } else {
                stores.append(store)
            }
        }
        return stores.sorted { $0.location.distance(from: location) < $1.location.distance(from: location) }
    }

    /// A place the user typed (ZIP code, city or address) could not be found on the map.
    struct PlaceNotFound: LocalizedError {
        var text: String
        var errorDescription: String? { "Couldn't find \u{201C}\(text)\u{201D} on the map. Try a ZIP code or a city and state." }
    }

    /// Finds the place the user typed, so stores can be searched around it without the phone's
    /// own location.
    static func place(matching text: String) async throws -> (name: String, location: CLLocation) {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = text
        request.resultTypes = .address
        // The app covers stores in the United States; this keeps a bare ZIP code from matching
        // a postal code somewhere else.
        request.region = MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 39.5, longitude: -98.35),
            latitudinalMeters: 4_500_000,
            longitudinalMeters: 5_500_000
        )
        let response = try await MKLocalSearch(request: request).start()
        guard let item = response.mapItems.first else { throw PlaceNotFound(text: text) }
        let name = item.addressRepresentations?.cityName ?? item.name ?? text
        return (name, item.location)
    }

    private static func makeStore(retailer: Retailer, name: String, item: MKMapItem) -> Store {
        let full = item.address?.fullAddress ?? ""
        let parsed = parse(address: full)
        let city = item.addressRepresentations?.cityName ?? parsed.city
        let identity = RetailerClient.identity(inWebsite: item.url, retailer: retailer)
        return Store(
            retailer: retailer,
            number: identity?.number,
            name: name,
            street: parsed.street,
            city: city,
            state: parsed.state,
            postalCode: parsed.postalCode,
            latitude: item.location.coordinate.latitude,
            longitude: item.location.coordinate.longitude,
            website: item.url,
            pagePath: identity?.pagePath
        )
    }

    /// Splits "7100 North Fwy, Fort Worth, TX  76137, United States" into its parts.
    static func parse(address: String) -> (street: String, city: String, state: String, postalCode: String) {
        let flat = address.replacing("\n", with: ", ")
        let parts = flat.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var state = ""
        var postalCode = ""
        var stateIndex: Int?
        for (index, part) in parts.enumerated() {
            if let match = part.firstMatch(of: /^([A-Z]{2})\s+(\d{5})(?:-\d{4})?$/) {
                state = String(match.1)
                postalCode = String(match.2)
                stateIndex = index
                break
            }
        }
        if stateIndex == nil, let match = flat.firstMatch(of: /\b([A-Z]{2})\s+(\d{5})\b/) {
            state = String(match.1)
            postalCode = String(match.2)
        }
        let street = parts.first ?? ""
        var city = ""
        if let stateIndex, stateIndex >= 1 {
            city = parts[stateIndex - 1]
            if stateIndex == 1 { city = "" }
        }
        return (street, city, state, postalCode)
    }
}
