import Foundation

/// Turns whatever the camera or keyboard produced into codes the retailer sites can search for.
nonisolated struct ProductCode: Hashable, Sendable {
    enum Kind: String, Sendable {
        /// A 12-digit UPC-A (the barcode on the package).
        case upc
        /// A 13-digit EAN that is not a zero-padded UPC.
        case ean
        /// A shorter retailer number: Home Depot SKU, Lowe's item number, or a web ID.
        case storeNumber
    }

    var kind: Kind
    /// Canonical digits.
    var digits: String
    /// Search terms to try, most likely first.
    var searchTerms: [String]
    /// The code came off a shelf tag's own barcode, not a package. The SKU in it looks the item
    /// up fine, but that barcode must not be scanned at self-checkout; the UI can say so.
    var isShelfTag: Bool = false

    var label: String {
        switch kind {
        case .upc: "UPC \(digits)"
        case .ean: "EAN \(digits)"
        case .storeNumber: "Item \(digits)"
        }
    }
}

nonisolated enum BarcodeNormalizer {
    /// Returns nil when the text holds no usable product number.
    static func normalize(_ raw: String) -> ProductCode? {
        let digits = raw.filter(\.isNumber)
        guard digits.count >= 4, digits.count <= 14 else { return nil }
        // A long text payload with a few stray digits (a QR code URL, say) is not a product code.
        let nonDigits = raw.filter { !$0.isNumber && !$0.isWhitespace && $0 != "-" }
        guard nonDigits.count <= 2 else { return nil }

        // A Home Depot shelf tag's own barcode. Checked before the GTIN-14 case below, which
        // would otherwise strip its first and last digits and search for a product that
        // does not exist.
        if let sku = shelfTagSKU(raw) {
            return ProductCode(kind: .storeNumber, digits: sku, searchTerms: [sku], isShelfTag: true)
        }

        switch digits.count {
        case 14:
            // GTIN-14 case code: drop the packaging digit and recompute the check digit.
            let body = String(digits.dropFirst().dropLast())
            let ean = body + String(checkDigit(for: body))
            return fromEAN13(ean)
        case 13:
            return fromEAN13(digits)
        case 12:
            return ProductCode(kind: .upc, digits: digits, searchTerms: [digits, "0" + digits])
        case 8 where isValidGTIN(digits) == false:
            // Could be UPC-E; expand it so the sites can match the full UPC.
            if let expanded = expandUPCE(digits), isValidGTIN(expanded) {
                return ProductCode(kind: .upc, digits: expanded, searchTerms: [expanded, digits])
            }
            return ProductCode(kind: .storeNumber, digits: digits, searchTerms: [digits])
        case 10 where digits.hasPrefix("0000"):
            // A Home Depot SKU as old tags print it, 0000-728-081: the store number is the last
            // six digits, which is what the sites know it by.
            let short = String(digits.suffix(6))
            return ProductCode(kind: .storeNumber, digits: short, searchTerms: [short])
        default:
            return ProductCode(kind: .storeNumber, digits: digits, searchTerms: [digits])
        }
    }

    /// The barcode Home Depot prints on its shelf tags is Code 128 holding "9807" followed by
    /// the SKU: ten digits on current tags (98071006605421 is SKU 1006-605-421), six on old
    /// ones (9807514261 is SKU 514261). Returns the SKU, six digits when the tag pads it as
    /// 0000-xxx-xxx, or nil when the payload is not a shelf tag.
    ///
    /// Fourteen digits could also be a GTIN-14 case code. Those starting 9807 would be
    /// variable-measure items from one Italian GS1 prefix, so a 9807 payload is read as a shelf
    /// tag unless its SKU part looks nothing like a Home Depot SKU (which start 10 or 0000) and
    /// its GTIN check digit happens to be right.
    static func shelfTagSKU(_ raw: String) -> String? {
        // Spaces are dropped wherever they fall ("9807 1006605421"); anything else that is
        // not a digit means this is some other kind of code.
        let payload = raw.filter { !$0.isWhitespace }
        guard payload.hasPrefix("9807"), payload.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        let sku = String(payload.dropFirst(4))
        switch payload.count {
        case 14:
            if sku.hasPrefix("0000") { return String(sku.suffix(6)) }
            if !sku.hasPrefix("10"), isValidGTIN(payload) { return nil }
            return sku
        case 10:
            return sku
        default:
            return nil
        }
    }

    private static func fromEAN13(_ ean: String) -> ProductCode {
        if ean.hasPrefix("0") {
            let upc = String(ean.dropFirst())
            return ProductCode(kind: .upc, digits: upc, searchTerms: [upc, ean])
        }
        return ProductCode(kind: .ean, digits: ean, searchTerms: [ean])
    }

    /// GS1 check digit for a body of digits (the code without its last digit).
    static func checkDigit(for body: String) -> Int {
        var sum = 0
        for (offset, character) in body.reversed().enumerated() {
            guard let value = character.wholeNumberValue else { continue }
            sum += value * (offset.isMultiple(of: 2) ? 3 : 1)
        }
        return (10 - sum % 10) % 10
    }

    static func isValidGTIN(_ digits: String) -> Bool {
        guard [8, 12, 13, 14].contains(digits.count), digits.allSatisfy(\.isNumber),
              let last = digits.last?.wholeNumberValue else { return false }
        return checkDigit(for: String(digits.dropLast())) == last
    }

    /// Expands an 8-digit UPC-E (number system, six digits, check digit) to UPC-A.
    static func expandUPCE(_ code: String) -> String? {
        let d = Array(code)
        guard d.count == 8, d[0] == "0" || d[0] == "1" else { return nil }
        let m = Array(d[1...6]).map(String.init)
        let body: String
        switch m[5] {
        case "0", "1", "2":
            body = m[0] + m[1] + m[5] + "0000" + m[2] + m[3] + m[4]
        case "3":
            body = m[0] + m[1] + m[2] + "00000" + m[3] + m[4]
        case "4":
            body = m[0] + m[1] + m[2] + m[3] + "00000" + m[4]
        default:
            body = m[0] + m[1] + m[2] + m[3] + m[4] + "0000" + m[5]
        }
        return String(d[0]) + body + String(d[7])
    }
}
