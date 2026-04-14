import WebKit

final class CookieManager {
    static let shared = CookieManager()

    private var dataStore: WKWebsiteDataStore { .default() }

    func clearAll(completion: (() -> Void)? = nil) {
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        dataStore.fetchDataRecords(ofTypes: types) { [weak self] records in
            self?.dataStore.removeData(
                ofTypes: types,
                for: records
            ) {
                completion?()
            }
        }
    }

    func clearCookies(completion: (() -> Void)? = nil) {
        let types: Set<String> = [WKWebsiteDataTypeCookies]
        dataStore.fetchDataRecords(ofTypes: types) { [weak self] records in
            self?.dataStore.removeData(ofTypes: types, for: records) {
                completion?()
            }
        }
    }

    func clearCache(completion: (() -> Void)? = nil) {
        let types: Set<String> = [
            WKWebsiteDataTypeDiskCache,
            WKWebsiteDataTypeMemoryCache,
            WKWebsiteDataTypeOfflineWebApplicationCache,
        ]
        dataStore.fetchDataRecords(ofTypes: types) { [weak self] records in
            self?.dataStore.removeData(ofTypes: types, for: records) {
                completion?()
            }
        }
    }

    func listCookies(completion: @escaping ([HTTPCookie]) -> Void) {
        dataStore.httpCookieStore.getAllCookies { cookies in
            completion(cookies)
        }
    }
}
