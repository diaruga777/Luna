import LunaModels
import XCTest

/// Exercises retained Swift ingestion APIs independently of Reader's plugin-only
/// composition. Each test restores the host policy so plugin ownership tests
/// still run against the production default.
@MainActor
class LegacyURLBehaviorTestCase: XCTestCase {
    private var savedURLPolicy = false

    override func setUp() {
        super.setUp()
        savedURLPolicy = URLBehaviorPolicy.pluginsOnly
        URLBehaviorPolicy.pluginsOnly = false
    }

    override func tearDown() {
        URLBehaviorPolicy.pluginsOnly = savedURLPolicy
        super.tearDown()
    }
}
