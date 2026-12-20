import SwiftUI

/// The parts of a tag reading the user can correct.
enum TagEditField: String, Identifiable, Hashable {
    case price, was, date, sku

    var id: String { rawValue }
}

/// Corrects what the camera read off a tag. Text recognition misreads the brush-style prices
/// on these tags fairly often, so the price, WAS price, date and SKU can all be put right.
///
/// A field that was not read is empty ("Not read"), never zero.
struct TagEditSheet: View {
    var reading: TagReading
    /// The field to start in.
    var focus: TagEditField
    var onSave: (TagReading) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var price: String
    @State private var was: String
    @State private var hasDate: Bool
    @State private var date: Date
    @State private var sku: String
    /// The user looked at the price box and it does show the 1¢ mark.
    @State private var confirmedPenny = false
    @FocusState private var focused: TagEditField?

    init(reading: TagReading, focus: TagEditField = .price, onSave: @escaping (TagReading) -> Void) {
        self.reading = reading
        self.focus = focus
        self.onSave = onSave
        // A price that was only worked out from the tag's layout was not read: the field
        // starts empty ("Not read"), like any other field the camera did not read.
        _price = State(initialValue: Self.text(reading.priceIsInferred ? nil : reading.priceCents))
        _was = State(initialValue: Self.text(reading.wasCents))
        _hasDate = State(initialValue: reading.tagDate != nil || focus == .date)
        _date = State(initialValue: reading.tagDate ?? Calendar.current.startOfDay(for: .now))
        _sku = State(initialValue: reading.sku.map { TagPaper.printedSKU($0, retailer: reading.retailer) } ?? "")
        #if DEBUG
        // `PF_TAG_EDIT_FILL=price:0,was:,sku:12345` opens the sheet with that text typed in, to
        // show what it says about entries it will not accept.
        for (field, text) in ScanDebug.tagEditFill {
            switch field {
            case "price": _price = State(initialValue: text)
            case "was": _was = State(initialValue: text)
            case "sku": _sku = State(initialValue: text)
            default: break
            }
        }
        #endif
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    moneyRow("Price", text: $price, field: .price)
                    moneyRow("WAS price", text: $was, field: .was)
                    if reading.priceIsInferred, priceCents == nil {
                        Toggle("The price box shows the 1¢ mark", isOn: $confirmedPenny)
                    }
                } header: {
                    Text("Prices")
                } footer: {
                    Text(priceFooter)
                        .foregroundStyle(pricesAreValid ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
                }

                Section {
                    if hasDate {
                        DatePicker("Date", selection: $date, in: ...Date.now, displayedComponents: .date)
                        Button("Remove the date", role: .destructive) {
                            hasDate = false
                        }
                    } else {
                        Button {
                            hasDate = true
                        } label: {
                            LabeledContent("Date") {
                                Text("Not read")
                            }
                        }
                        .tint(.primary)
                        .accessibilityHint("Adds the date")
                    }
                } header: {
                    Text("Tag date")
                } footer: {
                    Text(dateFooter)
                }

                Section {
                    LabeledContent(reading.retailer.skuLabel) {
                        TextField("Not read", text: $sku)
                            .keyboardType(.numbersAndPunctuation)
                            .autocorrectionDisabled()
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .focused($focused, equals: .sku)
                    }
                } header: {
                    Text("Item number")
                } footer: {
                    Text(skuFooter)
                        .foregroundStyle(skuIsValid ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
                }
            }
            .navigationTitle("Edit tag")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(!isValid)
                }
            }
            .onAppear {
                if focus != .date { focused = focus }
            }
        }
    }

    private func moneyRow(_ label: String, text: Binding<String>, field: TagEditField) -> some View {
        LabeledContent(label) {
            HStack(spacing: 2) {
                Text("$")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Not read", text: text)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .focused($focused, equals: field)
                    .frame(minWidth: 90)
                    .fixedSize()
            }
        }
    }

    // MARK: Values

    private static func text(_ cents: Int?) -> String {
        guard let cents else { return "" }
        return String(format: "%d.%02d", cents / 100, cents % 100)
    }

    /// Nil for an empty field; `.failure` for text that is not an amount.
    static func amount(_ text: String) -> Result<Int?, AmountError> {
        // Keypads in some regions type a decimal comma, or digits that are not 0-9.
        let trimmed = String(text.trimmingCharacters(in: .whitespaces).replacing(",", with: ".").map { character in
            character.wholeNumberValue.flatMap { (0...9).contains($0) ? Character(String($0)) : nil } ?? character
        })
        if trimmed.isEmpty { return .success(nil) }
        // ASCII digits only, at most two decimals, and never zero: a field that was not read
        // is left empty, and $0.00 would be judged a penny.
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        guard trimmed.allSatisfy({ ($0.isASCII && $0.isNumber) || $0 == "." }), parts.count <= 2,
              parts.count < 2 || parts[1].count <= 2, trimmed != ".",
              let cents = Money.cents(from: trimmed), cents > 0, cents < 10_000_000 else { return .failure(.notAnAmount) }
        return .success(cents)
    }

    enum AmountError: Error { case notAnAmount }

    private var priceCents: Int? { try? Self.amount(price).get() }
    private var wasCents: Int? { try? Self.amount(was).get() }

    private var pricesAreValid: Bool {
        if case .failure = Self.amount(price) { return false }
        if case .failure = Self.amount(was) { return false }
        return true
    }

    private var skuDigits: String? {
        let digits = sku.filter(\.isNumber)
        return digits.isEmpty ? nil : TagRules.shortSKU(digits)
    }

    private var skuIsValid: Bool {
        guard sku.allSatisfy({ $0.isNumber || $0 == "-" || $0 == " " }) else { return false }
        guard let digits = skuDigits else { return true }
        switch reading.retailer {
        case .homeDepot: return digits.count == 10 || digits.count == 6
        case .lowes: return (3...12).contains(digits.count)
        }
    }

    private var isValid: Bool { pricesAreValid && skuIsValid }

    private var priceFooter: String {
        Self.priceFooter(priceCents: priceCents, wasCents: wasCents, isValid: pricesAreValid,
                         retailer: reading.retailer, looksLikePenny: reading.priceIsInferred && priceCents == nil)
    }

    /// The text under the price fields. A bottom price is written in cents and gets no
    /// percentage, and Lowe's bottom price (2¢) is not called a penny.
    static func priceFooter(priceCents: Int?, wasCents: Int?, isValid: Bool, retailer: Retailer, looksLikePenny: Bool) -> String {
        let bottom = TagRules.pennyRangeCents(for: retailer)
        let bottomEntry = String(format: "0.%02d", bottom)
        let bottomHint = retailer == .homeDepot ? "A penny tag is \(bottomEntry)." : "A tag at Lowe's bottom price is \(bottomEntry)."
        guard isValid else {
            return "That is not a price. Enter dollars and cents as printed, for example 34.69. \(bottomHint) Leave a field empty if the tag does not show it; zero is not a price."
        }
        let isBottom = TagRules.isBottomPrice(priceCents, for: retailer)
        var parts: [String] = []
        if let priceCents { parts.append(isBottom ? "Tag prints \(priceCents)¢" : "Price \(PennyAnalyzer.amountText(priceCents))") }
        if let wasCents { parts.append("WAS \(Money.string(wasCents))") }
        if let priceCents, let wasCents, wasCents > priceCents, !isBottom {
            // Nothing with a price is 100% off, though a few cents against a WAS price rounds to it.
            parts.append("\(min(Int((Double(wasCents - priceCents) / Double(wasCents) * 100).rounded()), 99))% off")
        }
        var text = parts.isEmpty ? "" : parts.joined(separator: " · ") + ". "
        if let priceCents, let wasCents, wasCents <= priceCents {
            text += "The WAS price is normally the higher one; check both. "
        }
        if looksLikePenny {
            text += "No price was read: the tag is laid out like a penny tag. Turn the switch on if the price box shows the 1¢ mark, or type the price it shows. "
        }
        return text + "Enter dollars and cents as printed, for example 34.69. \(bottomHint) Leave a field empty if the tag does not show it."
    }

    private var dateFooter: String {
        Self.dateFooter(retailer: reading.retailer, startsAtToday: hasDate && reading.tagDate == nil)
    }

    /// The text under the date. Where the date sits is Home Depot's layout, so a Lowe's tag
    /// is not told to look above the SKU. A date alone does not make a tag clearance (the
    /// rules call it a possible clearance tag), so the footer does not say it does.
    static func dateFooter(retailer: Retailer, startsAtToday: Bool) -> String {
        let rule = switch retailer {
        case .homeDepot: "The date printed above the SKU. It is the most telling mark on a clearance tag; regular and promo labels have none."
        case .lowes: "The date printed on the tag, if it has one."
        }
        // No date was read, and the picker has to start somewhere: say so.
        return startsAtToday ? "This starts at today. Set it to the date printed on the tag, or remove it if the tag has none. " + rule : rule
    }

    private var skuFooter: String {
        if !skuIsValid {
            switch reading.retailer {
            case .homeDepot: return "A Home Depot SKU has 10 digits (1006-605-421), or 6 on older tags (514-261)."
            case .lowes: return "Enter the item number as printed, digits only."
            }
        }
        switch reading.retailer {
        case .homeDepot: return "As printed above the barcode: 1006-605-421, or 514-261 for a six-digit SKU."
        case .lowes: return "The item number printed on the tag."
        }
    }

    private func save() {
        onSave(Self.saved(reading, typedPrice: priceCents, wasCents: wasCents,
                          tagDate: hasDate ? date : nil, sku: skuDigits, confirmedPenny: confirmedPenny))
        dismiss()
    }

    /// What Save keeps, given what the sheet's fields hold.
    ///
    /// The price field of a tag that is only laid out like a penny tag starts empty. Left
    /// empty with the switch off, the reading keeps its mark (still "Looks like a penny tag",
    /// still no price read), so correcting the SKU or the date does not lose it. Turning the
    /// switch on, or typing the price in, is the user reading the price box: the price is
    /// then one that was read.
    static func saved(_ reading: TagReading, typedPrice: Int?, wasCents: Int?, tagDate: Date?,
                      sku: String?, confirmedPenny: Bool) -> TagReading {
        guard reading.priceIsInferred else {
            return corrected(reading, priceCents: typedPrice, wasCents: wasCents, tagDate: tagDate, sku: sku)
        }
        return corrected(reading, priceCents: typedPrice ?? reading.priceCents, wasCents: wasCents, tagDate: tagDate, sku: sku,
                         confirmedPenny: confirmedPenny || typedPrice != nil)
    }

    /// The reading with the user's values in place and its kind judged again.
    static func corrected(_ reading: TagReading, priceCents: Int?, wasCents: Int?, tagDate: Date?,
                          sku: String?, confirmedPenny: Bool = false) -> TagReading {
        var updated = reading
        updated.priceCents = priceCents
        if priceCents != reading.priceCents || confirmedPenny { updated.priceIsInferred = false }
        updated.wasCents = wasCents
        if wasCents != nil {
            updated.hasWasMarker = true
        } else if reading.wasCents != nil {
            // The user took the amount out: the tag has no WAS price as far as they can see.
            // (A marker the camera saw with no amount under it is left alone.)
            updated.hasWasMarker = false
        }
        updated.tagDate = tagDate.map { Calendar.current.startOfDay(for: $0) }
        updated.sku = sku
        updated.kind = TagRules.kind(of: updated)
        return updated
    }

    #if DEBUG
    /// Applies a `PF_TAG_FIX` launch option ("price:4.98,date:2026-02-03") through `corrected`.
    static func launchFix(_ text: String, to reading: TagReading) -> TagReading {
        var price = reading.priceCents, was = reading.wasCents, date = reading.tagDate, sku = reading.sku
        for part in text.split(separator: ",") {
            let pair = part.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard let field = pair.first else { continue }
            let value = pair.count > 1 ? pair[1] : ""
            switch field {
            case "price": price = try? amount(value).get()
            case "was": was = try? amount(value).get()
            case "date":
                let parts = value.split(separator: "-").compactMap { Int($0) }
                date = parts.count == 3
                    ? Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
                    : nil
            case "sku": sku = value.isEmpty ? nil : TagRules.shortSKU(value.filter(\.isNumber))
            default: break
            }
        }
        return corrected(reading, priceCents: price, wasCents: was, tagDate: date, sku: sku)
    }
    #endif
}
