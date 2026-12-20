import Foundation
#if DEBUG
import UIKit
#endif

/// One page of the in-app field guide.
///
/// The guide is CentSeeker's own summary of how clearance and penny items work, written from
/// PennyCentral's public guide and FAQ (pennycentral.com/guide, updated August 2026) and from
/// what shoppers report. It is kept as data so the same wording can be shown in the Learn tab
/// and beside a scan result.
///
/// Rules every sentence here follows (checked by `GuideCheck` in debug builds):
/// - Nothing advises avoiding, misleading or out-pacing store staff, hiding or moving stock,
///   switching tags, covering codes or arguing past a refusal. A store may decline a sale and
///   that is the store's call.
/// - A retailer's internal policy, devices and process are attributed ("PennyCentral's guide
///   says", "shoppers report") or left out.
/// - Bottom prices are written in cents (1¢, 2¢). Lowe's has a 2¢ bottom price, never a
///   "penny", and gets no 7 to 13 week window.
/// - Weeks are elapsed weeks since the tag date ("9 weeks on clearance"), never ordinals.
/// - "The app" is never used for CentSeeker; a retailer's own app is named.
struct GuideTopic: Identifiable, Hashable {
    enum Callout: Hashable {
        /// The thing to remember.
        case rule
        /// A mistake to avoid.
        case warning
        case tip
    }

    struct Row: Hashable {
        var label: String
        var value: String
    }

    /// Which mock tag to draw.
    enum TagExample: Hashable {
        case clearanceYellow, clearanceWhite, promoYellow, penny
    }

    enum Block: Hashable {
        case text(String)
        case heading(String)
        case bullets([String])
        case steps([String])
        case callout(Callout, title: String, body: String)
        case rows([Row])
        case tag(TagExample, caption: String)
        /// A retailer's four markdown stages, drawn as a ladder.
        case stages(Retailer)
    }

    var id: String
    var title: String
    var symbol: String
    /// One line shown under the title in the list.
    var summary: String
    var blocks: [Block]
}

/// A rough step in a clearance item's life. The guide calls these a mental model, not a schedule.
struct MarkdownStageInfo: Identifiable, Hashable {
    /// The tag reader's stage names: "early", "middle", "late", "penny".
    var id: String
    var name: String
    /// When the stage tends to come, counted from the tag date. Empty when nothing is known
    /// (Lowe's publishes no schedule and gets no window).
    var timing: String
    var discount: String
    var advice: String
}

struct ChecklistSection: Identifiable, Hashable {
    struct Item: Identifiable, Hashable {
        var id: String
        var text: String
    }

    var id: String
    var title: String
    var items: [Item]
}

/// A page outside the app that the Learn tab links to. It opens in the browser.
struct GuideLink: Identifiable, Hashable {
    var id: String
    var title: String
    /// Who runs the page, when the title alone could be read as a retailer's own.
    var detail: String?
    var symbol: String
    var url: URL
}

enum GuideContent {
    static let sourceURL = URL(string: "https://www.pennycentral.com/guide")!
    static let faqURL = URL(string: "https://www.pennycentral.com/faq")!
    static let pennyListURL = URL(string: "https://www.pennycentral.com/penny-list")!
    static let clearanceFinderURL = URL(string: "https://www.pennycentral.com/clearance")!
    static let reportURL = URL(string: "https://www.pennycentral.com/report-find")!
    static let groupURL = URL(string: "https://www.facebook.com/groups/homedepotonecent")!

    /// The one wording of the independence statement, used wherever the app makes it.
    static let notAffiliated = "CentSeeker is not affiliated with, endorsed by or sponsored by The Home Depot, Lowe's or PennyCentral."

    /// Under "The method" on the first screen of the Learn tab.
    static let methodFooter = "The signals tell you what to check. The register is the proof, not the shelf tag and not a list. \(notAffiliated)"

    /// Under the links at the end of the Learn tab.
    static let sourcesNote = "This guide summarizes the August 2026 version of PennyCentral's guide and what shoppers report, in CentSeeker's own words. It is not Home Depot's or Lowe's policy, and stores differ. Respect store employees and follow store policy."

    /// At the foot of every guide page, so a page opened from a scan result carries it too.
    static let topicFootnote = "Written from public guides and shoppers' reports, in CentSeeker's own words. It is not a retailer's policy, and stores differ. \(notAffiliated)"

    static let placeholderMessage = "How clearance and penny items work, one page at a time."

    static let links: [GuideLink] = [
        GuideLink(id: "guide", title: "PennyCentral's guide", detail: nil, symbol: "book", url: sourceURL),
        GuideLink(id: "faq", title: "PennyCentral's FAQ", detail: nil, symbol: "questionmark.circle", url: faqURL),
        GuideLink(id: "list", title: "PennyCentral's Penny List", detail: nil, symbol: "list.bullet", url: pennyListURL),
        GuideLink(id: "finder", title: "PennyCentral's Clearance Finder", detail: nil, symbol: "tag", url: clearanceFinderURL),
        GuideLink(id: "report", title: "Report a find to PennyCentral", detail: nil, symbol: "square.and.pencil", url: reportURL),
        GuideLink(id: "group", title: "Shoppers' Facebook group", detail: "Unofficial. Not run by Home Depot.", symbol: "person.2", url: groupURL),
    ]

    /// The whole method, short enough to read in the parking lot.
    static let quickSteps: [String] = [
        "Read what is printed on the tag. A date and a WAS price make it clearance. The date and the size of the cut matter. The color and the price ending do not.",
        "Look for two or three signals on the same item: an old tag date, a deep cut, a report from another shopper, or a store page that shows a price but no stock.",
        "A signal is not a price. The register is the only proof. Scan the UPC on the package, not the barcode on the shelf tag.",
        "If it rings up 1¢, the store may sell it or may decline. That is the store's call. Be polite and accept the answer.",
        "Log the result in CentSeeker. Your own results at your own store are the best evidence you will have.",
    ]

    /// Home Depot's stages, as PennyCentral's guide gives them.
    static let homeDepotStages: [MarkdownStageInfo] = [
        MarkdownStageInfo(id: "early", name: "First markdown", timing: "Around the tag date", discount: "About 10 to 25% off",
                          advice: "Note the date. Usually a small cut."),
        MarkdownStageInfo(id: "middle", name: "Middle markdown", timing: "Some weeks after the tag date", discount: "About 30 to 50% off",
                          advice: "Worth tracking. Look for other signals."),
        MarkdownStageInfo(id: "late", name: "Late markdown", timing: "About 7 to 13 weeks after the tag date", discount: "About 60 to 90% off",
                          advice: "Worth checking often. PennyCentral's guide says items here are often close to being pulled from sale."),
        MarkdownStageInfo(id: "penny", name: "Penny", timing: "Varies by store", discount: "1¢ at the register",
                          advice: "PennyCentral's guide says this marks stock the store means to pull. Only the register shows this price, and the store may decline to sell."),
    ]

    /// Lowe's publishes no schedule, so its stages are depths only: no timing, no window, and
    /// a 2¢ bottom price where Home Depot has its penny.
    ///
    /// The guide does not draw this ladder: the stages are Home Depot's, and the Lowe's page
    /// says so. It is here so that `MarkdownStagesView(retailer: .lowes)` can never show a
    /// Lowe's tag Home Depot's timing or a "Penny" row, should a screen place one on a ladder.
    static let lowesStages: [MarkdownStageInfo] = [
        MarkdownStageInfo(id: "early", name: "Early markdown", timing: "", discount: "Under 30% off",
                          advice: "A small cut. Note the tag."),
        MarkdownStageInfo(id: "middle", name: "Middle markdown", timing: "", discount: "30 to 59% off",
                          advice: "Worth tracking."),
        MarkdownStageInfo(id: "late", name: "Late markdown", timing: "", discount: "60% off or more, or long on clearance",
                          advice: "Each Lowe's store sets its own pace, so there is no schedule to go by."),
        MarkdownStageInfo(id: "penny", name: "Bottom price", timing: "", discount: "2¢ at the register",
                          advice: "Shoppers report that 2¢ marks an item as written off. Many stores will not sell it."),
    ]

    static func stages(for retailer: Retailer) -> [MarkdownStageInfo] {
        switch retailer {
        case .homeDepot: homeDepotStages
        case .lowes: lowesStages
        }
    }

    /// The same caution at the top of every page that describes how Home Depot works inside.
    private static let homeDepotSourcing = GuideTopic.Block.callout(
        .tip, title: "How sure is this?",
        body: "Home Depot publishes none of this. It comes from PennyCentral's guide and from what shoppers report. Stores differ."
    )

    static let topics: [GuideTopic] = [
        GuideTopic(
            id: "what",
            title: "What a penny item is",
            symbol: "centsign.circle.fill",
            summary: "Stock a store meant to pull from sale that still rings up 1¢.",
            blocks: [
                homeDepotSourcing,
                .text("A penny item is a product that rings up 1¢ at a Home Depot register. It is not a sale and it is never advertised. PennyCentral's guide describes it as stock the store meant to take off the sales floor and has not removed yet."),
                .bullets([
                    "The price is in the register. It shows when the barcode on the package is scanned, and almost nowhere else.",
                    "The store is not offering it. The 1¢ marks an item that is leaving the store's stock.",
                    "It is priced store by store. The same item can be 1¢ at one store, full price at the next and half off at a third.",
                ]),
                .heading("Where and when"),
                .bullets([
                    "Any department. Clearance now mostly stays on its normal shelf, beside full-price stock.",
                    "Any day. There is no schedule a shopper can see.",
                    "Not often. PennyCentral's guide says there are no guaranteed finds.",
                ]),
                .heading("A store may decline"),
                .text("The item was meant to leave the shelf, so a store may decline to sell it. Shoppers report that this varies by store, by manager and by day. That is the store's call. Do not argue it at the register."),
                .callout(.rule, title: "Keep this straight",
                         body: "PennyCentral's guide says two common claims are both wrong: that a store has to sell a penny item, and that a manager cannot. CentSeeker cannot tell you what a store will do. Ask politely and accept the answer."),
                .text("This page is about Home Depot. Lowe's has a different bottom price. See “Lowe's works differently”."),
            ]
        ),
        GuideTopic(
            id: "clearance",
            title: "How clearance works",
            symbol: "tag.fill",
            summary: "Store by store, in stages, on the normal shelf.",
            blocks: [
                .text("Clearance is how a store sells off stock it will not reorder. The price steps down in stages until the item sells out or the store pulls what is left from sale."),
                .heading("Each store runs its own"),
                .text("Clearance prices are set store by store. PennyCentral's guide says departments move at different speeds too: seasonal stock drops fast after an aisle reset, and everyday items linger. A price at one store says little about the next."),
                .heading("The markdown stages"),
                .stages(.homeDepot),
                .text("These stages are PennyCentral's rough model for Home Depot, not a schedule. Use them to decide what to track, not to predict a date or a price. Many items sell out before the last stage and never reach 1¢."),
                .heading("It stays on the normal shelf"),
                .text("Stores used to gather clearance on endcaps, the shelves at the end of an aisle. PennyCentral's guide says many Home Depot stores have phased those out. Clearance now usually stays in the item's normal spot and runs through its markdowns beside full-price stock."),
                .text("Whole product groups tend to go to clearance together. When one item is marked down, check the rest of its line."),
                .callout(.rule, title: "In CentSeeker",
                         body: "In the Deals tab, Clearance lists what your store's page shows as marked down. For Home Depot it can add what PennyCentral's Clearance Finder has recorded. A record is an earlier reading shown with its age, not a live price."),
            ]
        ),
        GuideTopic(
            id: "tags",
            title: "Reading a clearance tag",
            symbol: "doc.text.viewfinder",
            summary: "Date, WAS price and price ending, and why color proves nothing.",
            blocks: [
                .text("A Home Depot clearance tag carries two marks that other labels do not: a date and a WAS price. PennyCentral's guide says older tags do not print the word “Clearance” at all, and newer ones do."),
                .tag(.clearanceYellow, caption: "A clearance tag. The date sits above the item number and the WAS price is on the right. Newer tags also print CLEARANCE beside the UPC digits."),
                .heading("The date"),
                .text("The date is the best clock a shopper has. PennyCentral's guide says it shows when the item's clearance clock started. An older date usually means more time on clearance. CentSeeker counts full weeks from it, such as “9 weeks on clearance”."),
                .heading("The WAS price"),
                .text("WAS is the earlier price. The gap between it and the tag's price is the depth of the cut. A bigger gap usually means a later stage."),
                .heading("Tag color"),
                .rows([
                    GuideTopic.Row(label: "Yellow, with a date and WAS", value: "Clearance."),
                    GuideTopic.Row(label: "White, with CLEARANCE and WAS", value: "Still clearance. PennyCentral's guide says stores print on white paper when the yellow runs out. Read it exactly like a yellow one."),
                    GuideTopic.Row(label: "Yellow, no date, no WAS", value: "Not clearance. A promotion, or a regular price printed on yellow paper."),
                ]),
                .tag(.clearanceWhite, caption: "A white clearance tag. Same layout, with a date and a WAS price."),
                .tag(.promoYellow, caption: "Yellow, but no date and no WAS price: a regular or promotional label. Color alone proves nothing."),
                .heading("What to trust, in order"),
                .steps([
                    "The date. An older date usually means more time on clearance.",
                    "The WAS gap. A bigger gap usually means a deeper cut.",
                    "The aisle and bay printed bottom left.",
                    "The price ending, last and least.",
                ]),
                .callout(.rule, title: "The ending is not a calendar",
                         body: "Endings used to step down a ladder: .97, then .06 or .04, then .03 or .02, then 1¢. PennyCentral's guide says that ladder no longer holds. The same ending now means different things at different stores and in different weeks. It shows one thermostat photographed at $32.98, $29.00, $25.06, $16.00 and $8.33. No ladder, only a falling price."),
                .callout(.warning, title: "A .01 ending is not a penny",
                         body: "$61.01 is a markdown price. A penny is 1¢ in total. The ending does not say where the price goes next."),
                .heading("A tag that prints 1¢"),
                .tag(.penny, caption: "This tag prints 1¢. CentSeeker words that “Tag prints 1¢”. It is what the tag says, not a register result."),
                .text("On a penny tag the 1¢ is a large graphic, not printed digits, and the camera cannot always read it as text. When CentSeeker works the price out from the tag's layout, it says “Looks like a penny tag” and shows “Not read” where the price would go. Check it against the tag."),
                .heading("The barcode on the tag"),
                .text("The tag's barcode is the shelf tag's own code, not the product's UPC. Scan it in CentSeeker to find the item. At a register, scan the UPC on the package. The tag's barcode is not made for checkout."),
            ]
        ),
        GuideTopic(
            id: "timing",
            title: "Tag dates and timing",
            symbol: "calendar.badge.clock",
            summary: "Weeks since the tag date. A rough clock, not a schedule.",
            blocks: [
                .callout(.tip, title: "How sure is this?",
                         body: "Home Depot publishes no schedule. PennyCentral's guide gives rough ranges and says they vary by store. The patterns below come from shoppers, who report plenty of exceptions."),
                .heading("Counting from the tag date"),
                .text("CentSeeker counts full weeks since the date on the tag. Under 7 days is “under a week”. 63 days is “9 weeks on clearance”."),
                .rows([
                    GuideTopic.Row(label: "Under 7 weeks after the tag date", value: "Early and middle markdowns. Note the date and track the item."),
                    GuideTopic.Row(label: "7 to 13 weeks after the tag date", value: "PennyCentral's guide puts late markdowns here, about 60 to 90% off. Worth checking often."),
                    GuideTopic.Row(label: "More than 13 weeks after the tag date", value: "Past PennyCentral's range. The item may have sold out or been pulled from sale, or the store may run slow."),
                ]),
                .text("Sources do not agree on whether a tag reprinted at a lower price keeps its first date. When you scan more than one tag for a tracked item, CentSeeker counts from the earliest date it has read."),
                .heading("Two patterns shoppers describe"),
                .text("A guide shared among Home Depot shoppers describes two patterns, both counted from the tag date. It ties them to price endings, which PennyCentral's guide says no longer hold, so treat them as rough."),
                .bullets([
                    "A short pattern: about 75% off around 5 weeks after the tag date, and 1¢ in the register around 7 weeks after.",
                    "A long pattern: about 75% off around 10 weeks after the tag date, and 1¢ in the register around 13 weeks after.",
                    "PennyCentral's guide says seasonal stock drops faster after an aisle reset.",
                    "An old date with a small cut is not a late markdown. The date and the depth have to agree.",
                ]),
                .heading("Which day"),
                .text("PennyCentral's FAQ says there is no best day across stores. Some shoppers say price changes tend to land early in the week. Nothing published confirms it."),
                .heading("Lowe's"),
                .text("These patterns are Home Depot's. For a Lowe's tag, CentSeeker shows only how long the item has been on clearance."),
                .callout(.rule, title: "What CentSeeker does with it",
                         body: "Scan a dated tag and CentSeeker shows how many weeks the item has been on clearance. For a tracked Home Depot item it also shows the window of 7 to 13 weeks after the tag date. You can set a reminder for it. That is a window to check in, not a prediction."),
            ]
        ),
        GuideTopic(
            id: "signals",
            title: "Signals worth checking",
            symbol: "square.stack.3d.up.fill",
            summary: "One signal is never enough. Look for two or three.",
            blocks: [
                .text("Penny items rarely look obvious. PennyCentral's guide says most are ordinary-looking stock with one or two details that do not fit."),
                .heading("In the store"),
                .bullets([
                    "The shelf looks wrong. The item is not in its normal spot, or there are very few where there should be many.",
                    "A clearance tag is on it or near it, at any price.",
                    "The tag is old and the cut is deep: dated 7 weeks ago or more, and 60% off or more.",
                ]),
                .heading("On a screen"),
                .bullets([
                    "The Home Depot app or site shows a price for your store beside “Not available in store” or “Out of stock”.",
                    "Other shoppers reported the item at 1¢. In the Deals tab, see Reported pennies.",
                    "PennyCentral flags it as a Possible penny. That is its estimate from the item's markdown history, not a report.",
                    "The price has dropped since you started tracking it.",
                ]),
                .text("Each is weak alone. A missing item may have sold out. A clearance tag may be an early markdown. “Not available in store” may mean the store never stocked the item, or that it is inactive and still full price."),
                .callout(.rule, title: "A filter, not proof",
                         body: "When two or three signals point at the same item, it is worth a price check at the register. The signals tell you what to check. Only the register tells you the price."),
                .heading("The Home Depot app's banner"),
                .text("PennyCentral's guide calls “Not available in store” on an item that still shows a price one of the stronger signals. It reads the same in every department. It only counts beside other signals."),
                .text("Do not expect the Home Depot app or site to show 1¢. PennyCentral's FAQ says the Home Depot app usually does not show penny prices. For some clearance items the product page shows only the online price, with a “See In-Store Clearance Price” link. CentSeeker marks those “Online price only”."),
                .heading("Marks on the box"),
                .text("Handwriting on a box, such as letters, a code or a scribble, is a reason to check and nothing more. PennyCentral's guide says stores also mark damaged, returned and ordinary pulled stock, and those can ring up at full price."),
            ]
        ),
        GuideTopic(
            id: "evidence",
            title: "Scans and lookups",
            symbol: "text.magnifyingglass",
            summary: "What a scan or lookup can tell you, where it came from, and what it cannot know.",
            blocks: [
                .text("CentSeeker reads public store pages, PennyCentral's public lists and the tags you photograph. It has no connection to a store's register. Every price it shows says where it came from."),
                .heading("In the Scan tab"),
                .rows([
                    GuideTopic.Row(label: "Barcode", value: "Looks the item up on the store's page for your store: price, stock and aisle, when the page gives them. It is the page's price at the time it was read. The register can differ."),
                    GuideTopic.Row(label: "Clearance tag", value: "Reads what is printed: date, WAS price, price, SKU, aisle and bay, and the paper color. It is what the tag said on the day you scanned it. A tag can be older than the price in the register."),
                ]),
                .heading("In the Deals tab"),
                .rows([
                    GuideTopic.Row(label: "Reported penny", value: "Another shopper reported the item at 1¢, on PennyCentral's Penny List. It is a lead for your store, not its price. Home Depot only."),
                    GuideTopic.Row(label: "Possible penny", value: "PennyCentral's estimate from an item's markdown history. Not a report and not a register result."),
                    GuideTopic.Row(label: "Record", value: "An earlier reading of a store's clearance price from PennyCentral's Clearance Finder, shown with its age. A record at the bottom price reads “recorded 1¢”. It is not a live price."),
                ]),
                .heading("When 1¢ is shown as a price"),
                .text("CentSeeker shows 1¢ as a price only when a store page showed it or your own register result did. The same goes for 2¢ at Lowe's. Anything else is worded as what it is."),
                .rows([
                    GuideTopic.Row(label: "“Tag prints 1¢”", value: "The tag you scanned prints the bottom price."),
                    GuideTopic.Row(label: "“Looks like a penny tag”", value: "The price was not read as text. It was worked out from the tag's layout, and the price reads “Not read”."),
                    GuideTopic.Row(label: "“recorded 1¢”", value: "A PennyCentral record, with its age."),
                ]),
                .heading("What it cannot tell you"),
                .bullets([
                    "What the register will charge today. Only scanning the UPC on the package at a register shows that.",
                    "Whether a store will sell an item. That is the store's call.",
                    "Whether the item is still on the shelf. Stock counts are records and can be wrong.",
                    "Whether the camera read a tag correctly. Check the date, WAS price and SKU against the tag, and fix them with Edit.",
                ]),
                .callout(.rule, title: "The only proof",
                         body: "A register result you log yourself is the one reading that shows what a register charged. Log it on the item's page."),
            ]
        ),
        GuideTopic(
            id: "finding",
            title: "Finding clearance in a store",
            symbol: "magnifyingglass",
            summary: "Where to look, and when to ask an employee.",
            blocks: [
                .heading("Before the trip"),
                .bullets([
                    "In the Deals tab, open Clearance for your store and note what is marked down and where.",
                    "For Home Depot, Reported pennies in the Deals tab lists items other shoppers reported at 1¢. A report is a lead, not the price at your store.",
                    "In the Tracker tab, look over your tracked items for price drops and old tag dates.",
                ]),
                .heading("In the aisle"),
                .bullets([
                    "Look for yellow tags among the white ones, then read the tag. A date and a WAS price make it clearance. Yellow alone does not.",
                    "The tag prints the aisle and bay the item belongs to. CentSeeker shows the aisle and bay from the store's page when the page gives one.",
                    "Scan the tag in the Scan tab to log its date, WAS price and paper color. Track the item to see each new price.",
                ]),
                .heading("When it is not on its shelf"),
                .text("PennyCentral's guide lists where Home Depot stock that is off its shelf usually turns out to be:"),
                .steps([
                    "Overhead, on the high shelves above the selling shelves.",
                    "Mixed in with a newer version of the same product. Look behind and among the newer stock.",
                    "In the wrong overhead slot, or one aisle over.",
                ]),
                .text("Some stock is simply gone: sold, damaged, moved or already pulled. Not finding everything a list suggests is normal."),
                .heading("Ask an employee"),
                .text("If an item is out of reach or you cannot find it, ask an employee. They can look it up and bring it down. If the lookup shows the store has pulled the item from sale, the store may decline to sell it. That is the store's call."),
                .callout(.warning, title: "Ladders",
                         body: "PennyCentral's guide says the yellow rolling ladders are for customers and the orange ones are for employees only. Use a yellow ladder only within the reach it is built for. If you are not sure, ask. Never climb an orange ladder."),
                .heading("Stock counts are records"),
                .text("A count on a store page, or on the handheld an employee carries, is what the system believes. It is not a count of the shelf."),
                .bullets([
                    "Zero does not prove none exist. PennyCentral's guide says a count can be set to zero after a search that found nothing.",
                    "A count above zero does not prove any are there. Some may be gone, damaged or already in the back.",
                    "PennyCentral's guide says the Home Depot app often shows one fewer than the store's own count.",
                ]),
            ]
        ),
        GuideTopic(
            id: "scan",
            title: "Checking a price at the register",
            symbol: "barcode.viewfinder",
            summary: "The register is the only proof. What to scan, and what the store decides.",
            blocks: [
                .text("A tag, a store page and a report are all signals. The price the register returns is the proof. PennyCentral's guide calls this the verification scan."),
                .steps([
                    "Take one item to a register. Self-checkout and a staffed register show the same live price.",
                    "Scan the barcode on the package itself, the UPC.",
                    "If it shows 1¢, the item is priced at a penny. The store may sell it or may decline. Either is the store's call.",
                    "If it shows any other price, you can buy it at that price. Or hand it to the attendant and say you were checking a price.",
                ]),
                .callout(.warning, title: "Scan the package, not the tag",
                         body: "The barcode on a shelf tag is not the product's UPC, and it is not made for checkout. PennyCentral's guide calls scanning it the most common beginner mistake. Scan the package."),
                .heading("Finding the right barcode"),
                .bullets([
                    "A box can carry several barcodes and only one is the UPC. Compare the digits printed under each with the UPC CentSeeker shows for the item.",
                    "PennyCentral's guide says some stores have in-aisle price checkers, mostly where state law asks for them, such as Massachusetts. Its FAQ says a price checker can lag, so the register has the final say.",
                    "You can also ask an employee for a price check.",
                ]),
                .heading("Same SKU, different UPC"),
                .text("Two boxes can share Home Depot's item number and carry different UPCs. PennyCentral's guide says an older UPC can ring up 1¢ while a newer one rings up full price. Near-twins, such as a brushed-nickel and a chrome faucet, have different codes too. A result for one box holds only for boxes with the same UPC."),
                .heading("Self-checkout"),
                .text("Self-checkout rules are the store's. If the register asks for an employee, wait for them and say what you scanned. If the store asks you to use a staffed register, use it."),
                .callout(.rule, title: "Then log it",
                         body: "On the item's page in CentSeeker, log what the register did. Your own results at your own store are better evidence than any list."),
            ]
        ),
        GuideTopic(
            id: "pulled",
            title: "When a store says no",
            symbol: "hand.raised.fill",
            summary: "A store can decline a sale. A stop-sale is different again.",
            blocks: [
                homeDepotSourcing,
                .heading("Why a store may decline"),
                .text("PennyCentral's guide says a 1¢ price marks stock the store is removing. It says pulled items go to the back of the store, and from there are destroyed, returned to the vendor, sent to an overstock company or set aside for donation."),
                .text("So an item that rings up 1¢ is one the store did not mean to sell. The store may decline the sale and may take the item off the shelf. That is the store's call. Thank the employee and move on."),
                .heading("Declined or blocked"),
                .rows([
                    GuideTopic.Row(label: "Declined by the store", value: "The item scans and shows a price, and an employee declines the sale. PennyCentral's guide says this varies by store, employee and shift."),
                    GuideTopic.Row(label: "Stop-sale", value: "The register returns no price. PennyCentral's guide says the screen reads “Item is subject to a stop sale” and that no employee can override it. Treat it as a recall or hold. The item is not for sale."),
                    GuideTopic.Row(label: "Not in the system", value: "The register does not know the item. Shoppers report that it has dropped out of the store's file and generally cannot be sold."),
                ]),
                .text("A no at one store on one day says nothing about another item or another store. It is still a no for that item that day."),
                .callout(.rule, title: "Shop fairly",
                         body: "Respect store employees and follow store policy. Do not swap or move tags. Do not hide items for later. Do not argue at the register."),
            ]
        ),
        GuideTopic(
            id: "lowes",
            title: "Lowe's works differently",
            symbol: "wrench.and.screwdriver.fill",
            summary: "A 2¢ bottom price, no window, and two kinds of yellow tag.",
            blocks: [
                .callout(.tip, title: "How sure is this?",
                         body: "Lowe's publishes none of this. It comes from shoppers and deal writers, and they do not always agree. PennyCentral's guide is about Home Depot only."),
                .heading("The bottom price is 2¢"),
                .text("Shoppers report that a Lowe's item that has run out its markdowns rings up at exactly 2¢. CentSeeker calls that the bottom price. Shoppers report it marks an item as written off: meant to be destroyed, donated or sent back, not sold."),
                .bullets([
                    "The shelf tag usually still shows the last clearance price. The 2¢ shows only at the register, and the Lowe's app and site keep showing another price.",
                    "Shoppers report that the register asks for an employee, and that many stores will not sell an item at 2¢. That is the store's call.",
                    "A price that only ends in .02, such as $14.02, is ordinary clearance.",
                    "Nothing reliably shows a 2¢ item before the register. CentSeeker does not predict one.",
                ]),
                .heading("Read the words on the tag"),
                .rows([
                    GuideTopic.Row(label: "White", value: "Regular price."),
                    GuideTopic.Row(label: "Yellow, “Clearance”", value: "A permanent markdown. This is the one to track."),
                    GuideTopic.Row(label: "Yellow, “New Lower Price”", value: "Deal writers report a temporary markdown of about 60 days. Not clearance."),
                ]),
                .text("Yellow is ambiguous at Lowe's, so the printed wording decides. Tags carry an Item\u{00A0}# and a Model\u{00A0}#. Either finds the item in CentSeeker."),
                .heading("Prices and timing"),
                .bullets([
                    "Ignore the cents. Guides give contradictory ending codes for Lowe's.",
                    "Shoppers report cuts from about 10% up to 75% off, and sometimes 90%. Each store sets its own pace.",
                    "Lowe's publishes no schedule. For a Lowe's tag CentSeeker shows only how long the item has been on clearance, such as “9 weeks on clearance”.",
                    "Clearance is priced store by store. The Lowe's site and app often show the regular price while the shelf tag is lower.",
                ]),
                .text("The markdown stages and the timing in this guide are Home Depot's. They are not a guide to Lowe's."),
                .heading("Where to look"),
                .bullets([
                    "The Back Aisle, Lowe's name for its clearance area. Deal writers report it is usually along the back wall.",
                    "Clearance endcaps.",
                    "The item's normal aisle, where a yellow Clearance tag replaces the white one.",
                ]),
                .callout(.rule, title: "In CentSeeker",
                         body: "For Lowe's the Deals tab shows Clearance. The Reported pennies list is Home Depot only."),
            ]
        ),
        GuideTopic(
            id: "whynot",
            title: "What a register result means",
            symbol: "questionmark.diamond.fill",
            summary: "Each result, and what to do next.",
            blocks: [
                .rows([
                    GuideTopic.Row(label: "Rang up 1¢", value: "The register priced it at a penny. If the store sold it, that is a confirmed penny. You can report it to PennyCentral so its list stays useful."),
                    GuideTopic.Row(label: "Rang up 2¢ at Lowe's", value: "The bottom price. Shoppers report that it marks an item as written off, and that many stores will not sell it."),
                    GuideTopic.Row(label: "Rang up at a clearance price", value: "It may still be on its way down. The tag can be older than the register's price, so a price lower than the tag is normal too. Track it and note the tag date."),
                    GuideTopic.Row(label: "Rang up at full price", value: "Possible causes: a newer UPC under the same SKU, a tag sitting under the wrong product, or a “Not available in store” status that meant nothing. Compare the UPC digits on the package with the tag."),
                    GuideTopic.Row(label: "Register blocked the sale", value: "A stop-sale is a recall or hold, not a penny. The store cannot sell the item."),
                    GuideTopic.Row(label: "Register asked for an employee", value: "This happens for many reasons. PennyCentral's guide says scanning a shelf tag's barcode in place of the UPC is one. Wait for the employee and say what you scanned."),
                    GuideTopic.Row(label: "Staff declined the sale", value: "A store may decline. It is the store's call. Thank them and move on."),
                    GuideTopic.Row(label: "Not in the system", value: "Shoppers report that the item has dropped out of the store's file and generally cannot be sold."),
                    GuideTopic.Row(label: "Couldn't find it in the store", value: "Stock counts are records. It may have sold, moved or been pulled."),
                ]),
                .heading("Common wrong turns"),
                .bullets([
                    "A penny at one store says nothing about yours. Prices are set store by store.",
                    "Not every clearance item reaches 1¢. Many sell out first.",
                    "The Home Depot app shows the online or store page price. PennyCentral's FAQ says it usually does not show penny prices.",
                    "“Not available in store” also appears on items a store never stocked and on inactive items at full price. It only counts beside other signals.",
                    "A report is a lead and a record is an earlier reading. Neither is the price at your store today.",
                ]),
                .callout(.tip, title: "Log it",
                         body: "Log what happened on the item's page in CentSeeker. Your own results at your own store are better evidence than any list."),
            ]
        ),
        GuideTopic(
            id: "glossary",
            title: "Glossary",
            symbol: "character.book.closed.fill",
            summary: "SKU, UPC, WAS, NAIS, top stock and the rest.",
            blocks: [
                .heading("Numbers"),
                .rows([
                    GuideTopic.Row(label: "SKU", value: "Home Depot's own number for an item: 10 digits, or 6 on older tags. Printed on the tag as 1006-605-421."),
                    GuideTopic.Row(label: "UPC", value: "The 12 digits under the barcode on the package. The register goes by this, and one SKU can have more than one."),
                    GuideTopic.Row(label: "Internet #", value: "Home Depot's website number for a product. Not printed on shelf tags."),
                    GuideTopic.Row(label: "Item #", value: "Lowe's own number for an item."),
                    GuideTopic.Row(label: "WAS price", value: "The earlier price printed on a clearance tag. The gap to the current price is the depth of the cut."),
                    GuideTopic.Row(label: "Bottom price", value: "The lowest price a register shows: 1¢ at Home Depot, 2¢ at Lowe's."),
                ]),
                .heading("In CentSeeker"),
                .rows([
                    GuideTopic.Row(label: "Reported penny", value: "An item another shopper reported at 1¢. From PennyCentral's Penny List."),
                    GuideTopic.Row(label: "Possible penny", value: "PennyCentral's estimate that an item may ring up 1¢. Not a report."),
                    GuideTopic.Row(label: "Record", value: "An earlier reading from PennyCentral's Clearance Finder, shown with its age."),
                    GuideTopic.Row(label: "Track", value: "To follow an item in the Tracker tab: its prices, tag readings, notes and register results."),
                ]),
                .heading("Shoppers' shorthand"),
                .rows([
                    GuideTopic.Row(label: "Penny out", value: "To drop to 1¢."),
                    GuideTopic.Row(label: "NAIS / UAIS", value: "“Not available in store” / “unavailable in store”, as the Home Depot app words it."),
                    GuideTopic.Row(label: "OOS", value: "Out of stock."),
                    GuideTopic.Row(label: "SCO", value: "Self-checkout."),
                    GuideTopic.Row(label: "MET", value: "Home Depot's Merchandising Execution Team. Shoppers report that it changes tags and resets bays."),
                    GuideTopic.Row(label: "RTV", value: "Return to vendor. Shoppers report that stock marked RTV is leaving the store."),
                    GuideTopic.Row(label: "First Phone, Zebra", value: "Shoppers' names for the handheld scanner that store employees carry."),
                ]),
                .heading("Places"),
                .rows([
                    GuideTopic.Row(label: "Overhead, top stock", value: "The high shelves above the selling shelves."),
                    GuideTopic.Row(label: "Home bay", value: "The aisle and bay an item is assigned to. The tag prints it bottom left."),
                    GuideTopic.Row(label: "No home", value: "Shoppers' term for an item that no longer has an assigned bay."),
                    GuideTopic.Row(label: "Endcap", value: "The shelves at the end of an aisle."),
                    GuideTopic.Row(label: "Racetrack", value: "The main walkway around the store."),
                    GuideTopic.Row(label: "Back Aisle", value: "Lowe's name for its clearance area."),
                ]),
                .heading("Labels"),
                .rows([
                    GuideTopic.Row(label: "Stop-sale", value: "A recall or hold. The register blocks it. Not a penny."),
                    GuideTopic.Row(label: "New Lower Price", value: "A Lowe's label. Deal writers report it is a temporary price cut, not clearance."),
                    GuideTopic.Row(label: "Special Buy", value: "A Home Depot promotion label. Not clearance."),
                ]),
            ]
        ),
    ]

    static let checklist: [ChecklistSection] = [
        ChecklistSection(id: "before", title: "Before you go", items: [
            ChecklistSection.Item(id: "before.list", text: "Home Depot: in the Deals tab, check Reported pennies."),
            ChecklistSection.Item(id: "before.clearance", text: "In the Deals tab, open Clearance for your store and note late markdowns."),
            ChecklistSection.Item(id: "before.tracked", text: "In the Tracker tab, look over your tracked items for price drops and old tag dates."),
            ChecklistSection.Item(id: "before.upc", text: "Note the UPC of anything you plan to check."),
        ]),
        ChecklistSection(id: "aisle", title: "In the aisle", items: [
            ChecklistSection.Item(id: "aisle.signals", text: "Look for two or three signals before checking an item."),
            ChecklistSection.Item(id: "aisle.tag", text: "Scan the tag in the Scan tab: date, WAS price, color."),
            ChecklistSection.Item(id: "aisle.overhead", text: "Check one bay over and among newer stock. Ask an employee for anything overhead."),
            ChecklistSection.Item(id: "aisle.line", text: "Check the rest of the product line."),
        ]),
        ChecklistSection(id: "register", title: "At the register", items: [
            ChecklistSection.Item(id: "register.upc", text: "Scan the UPC on the package, not the barcode on the tag."),
            ChecklistSection.Item(id: "register.same", text: "Several boxes: check each has the same UPC."),
            ChecklistSection.Item(id: "register.accept", text: "Accept the result. The store may decline a sale, and that is its call."),
            ChecklistSection.Item(id: "register.log", text: "Log the result on the item's page in CentSeeker."),
            ChecklistSection.Item(id: "register.report", text: "Report a confirmed penny to PennyCentral so its list stays useful."),
        ]),
    ]

    /// The ticked checklist items in a stored value: a comma-separated list of item IDs. IDs
    /// this build no longer has (items removed from the checklist) are dropped, so a value
    /// stored by an earlier build still loads and never counts a tick nobody can see.
    static func checklistDone(from stored: String) -> Set<String> {
        let known = Set(checklist.flatMap(\.items).map(\.id))
        return Set(stored.split(separator: ",").map(String.init)).intersection(known)
    }

    static func topic(_ id: String) -> GuideTopic? {
        topics.first { $0.id == id }
    }
}

#if DEBUG
/// Holds every sentence the Learn tab shows to the guide's wording rules, and prints the
/// result as a table.
///
/// Launch with `PF_GUIDE_CHECK=1 PF_TAB=learn` (and `PF_DEMO=1`, so nothing is read from the
/// network). Every line is printed with the prefix `PF_GUIDE_CHECK`; the last line gives the
/// totals. A rule that fails prints each sentence that broke it.
enum GuideCheck {
    struct Line {
        var place: String
        var text: String
    }

    private static var hasRun = false

    /// Everything the Learn tab can show that is not a one-word heading.
    static var lines: [Line] {
        var out: [Line] = []
        func add(_ place: String, _ text: String?) {
            if let text, !text.isEmpty { out.append(Line(place: place, text: text)) }
        }
        for (index, step) in GuideContent.quickSteps.enumerated() { add("method.\(index + 1)", step) }
        add("method.footer", GuideContent.methodFooter)
        add("sources.note", GuideContent.sourcesNote)
        add("topic.footnote", GuideContent.topicFootnote)
        add("placeholder", GuideContent.placeholderMessage)
        for retailer in Retailer.allCases {
            for stage in GuideContent.stages(for: retailer) {
                let place = "stage.\(retailer.rawValue).\(stage.id)"
                add(place, stage.name)
                add(place, stage.timing)
                add(place, stage.discount)
                add(place, stage.advice)
            }
        }
        for topic in GuideContent.topics {
            let place = "topic.\(topic.id)"
            add(place, topic.title)
            add(place, topic.summary)
            for block in topic.blocks {
                switch block {
                case .text(let text), .heading(let text): add(place, text)
                case .bullets(let items), .steps(let items): items.forEach { add(place, $0) }
                case .callout(_, let title, let body):
                    add(place, title)
                    add(place, body)
                case .rows(let rows):
                    for row in rows {
                        add(place, row.label)
                        add(place, row.value)
                    }
                case .tag(let example, let caption):
                    add(place, caption)
                    add(place, ExampleTagView.accessibilityText(for: example))
                case .stages: break // Checked as `stage.<retailer>.<id>` above.
                }
            }
        }
        for section in GuideContent.checklist {
            add("checklist.\(section.id)", section.title)
            for item in section.items { add("checklist.\(item.id)", item.text) }
        }
        for link in GuideContent.links {
            add("link.\(link.id)", link.title)
            add("link.\(link.id)", link.detail)
        }
        return out
    }

    /// The lines that are about Lowe's and nothing else.
    static var lowesLines: [Line] {
        lines.filter { $0.place == "topic.lowes" || $0.place.hasPrefix("stage.lowes.") }
    }

    static func runIfRequested() {
        guard !hasRun, ProcessInfo.processInfo.environment["PF_GUIDE_CHECK"] != nil else { return }
        hasRun = true
        var passed = 0
        var failed = 0

        func report(_ name: String, _ offenders: [String], detail: String = "") {
            if offenders.isEmpty {
                passed += 1
                print("PF_GUIDE_CHECK ok   \(name)\(detail.isEmpty ? "" : ": \(detail)")")
            } else {
                failed += 1
                for offender in offenders { print("PF_GUIDE_CHECK FAIL \(name): \(offender)") }
            }
        }

        /// No line may match `pattern` once the phrases in `allow` are taken out of it.
        func banned(_ name: String, _ pattern: String, allow: [String] = [], in set: [Line]? = nil) {
            let set = set ?? lines
            let offenders = set.filter { line in
                var text = line.text
                for phrase in allow { text = text.replacingOccurrences(of: phrase, with: " ", options: .caseInsensitive) }
                return text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
            }
            report(name, offenders.map { "[\($0.place)] \($0.text)" }, detail: "\(set.count) lines")
        }

        func expect(_ name: String, _ condition: Bool, _ detail: String) {
            report(name, condition ? [] : [detail], detail: detail)
        }

        func text(of topicID: String) -> String {
            lines.filter { $0.place == "topic.\(topicID)" }.map(\.text).joined(separator: " ")
        }

        let all = lines
        print("PF_GUIDE_CHECK info \(all.count) lines, \(GuideContent.topics.count) topics, \(GuideContent.checklist.flatMap(\.items).count) checklist items")

        // Decision 1: bottom prices in cents.
        banned("bottom price written in cents, never dollars", #"\$0\.\d\d|\b0\.0\d"#)
        // Decision 8: plain text.
        banned("no exclamation mark", "!")
        banned("no em or en dash", "[—–]")
        banned("no curly apostrophe", "[’‘]")
        report("no emoji", all.filter { line in
            line.text.unicodeScalars.contains { $0.properties.isEmojiPresentation || $0.value >= 0x1F000 }
        }.map { "[\($0.place)] \($0.text)" })
        // Decision 5: US spelling.
        banned("US spelling", #"colour|recognis|summaris|organis|centre\b|labelled|cancelled|\bgrey\b|favour|car park|whilst|learnt|judgement"#)
        // Decision 3: elapsed weeks.
        banned("weeks are elapsed, never ordinal", #"\bweeks?\s+\d|\b\d+(st|nd|rd|th)\s+week|\b(first|seventh|thirteenth)\s+week"#)
        banned("7 and 13 weeks are counted after the tag date", #"\b(7|13) weeks\b(?! (after the tag date|after\b|ago\b))"#)
        // Decision 7: nothing coaches a shopper around the store.
        banned("no coaching to avoid, mislead or out-pace staff",
               #"quiet|thumb|\bQR\b|say nothing|never ask|don't ask|do not ask|draws? attention|\balert|can react|before staff|stash|discreet|ends the hunt|real opening|face value|push for|silent|get around|out of sight|\bcover(s|ed|ing)?\b|whole stack|go back for"#)
        banned("hiding is named only to forbid it", #"\bhid(e|es|ing|den)\b"#, allow: ["Do not hide items for later"])
        banned("tags are swapped or moved only to forbid it", #"\b(swap|switch|move)\w* (a |the )?(tag|label)|\b(swap|switch)\b"#, allow: ["Do not swap or move tags"])
        banned("arguing is named only to forbid it", #"\bargu"#, allow: ["Do not argue"])
        // Decision 7: retailer policy and devices attributed or gone.
        banned("no retailer policy claim", #"policy|as of (may|\d)|must sell|their job|employees (can't|cannot|can buy)|on or off the clock"#,
               allow: ["follow store policy", "not Home Depot's or Lowe's policy", "not a retailer's policy"])
        banned("staff devices are attributed", #"first phone|zebra|handheld"#,
               allow: ["First Phone, Zebra", "Shoppers' names for the handheld scanner that store employees carry", "or on the handheld an employee carries, is what the system believes"])
        for id in ["what", "finding", "scan", "pulled"] {
            expect("a refusal is the store's call [\(id)]", text(of: id).contains("the store's call"), "says “the store's call”")
        }
        expect("a refusal is the store's call [method]", GuideContent.quickSteps.contains { $0.contains("That is the store's call. Be polite and accept the answer.") }, "method says to accept the answer")
        expect("self-checkout rules are the store's", text(of: "scan").contains("Self-checkout rules are the store's."), "stated in the register page")
        // Decision 4: names.
        banned("tabs and lists named as in the app", #"clearance tab|penny leads?|penny finds|community penny list|\bwatch\w*|\bsaved?\b"#)
        banned("Penny List only as PennyCentral's Penny List", "penny list", allow: ["PennyCentral's Penny List"])
        banned("the app always means a named app", #"\bapps?\b"#, allow: ["Home Depot app", "Lowe's app", "Lowe's site and app"])
        expect("names the Deals lists", text(of: "finding").contains("In the Deals tab, open Clearance") && text(of: "finding").contains("Reported pennies in the Deals tab"), "Clearance and Reported pennies are lists in Deals")
        expect("names the Tracker tab", all.contains { $0.text.contains("In the Tracker tab") }, "Tracker tab")
        // Decision 2: Lowe's.
        let lowes = lowesLines
        banned("Lowe's bottom price is never a penny", #"\bpenn(y|ies)\b"#, allow: ["Reported pennies"], in: lowes)
        banned("Lowe's gets no window and no prediction", #"window|7 to 13|\b13 weeks|predict"#, allow: ["no window", "does not predict"], in: lowes)
        banned("Lowe's bottom price is 2¢ only", "1¢|6¢|or less", in: lowes)
        expect("Lowe's bottom price is exactly 2¢", text(of: "lowes").contains("exactly 2¢") && text(of: "lowes").contains("bottom price"), "“exactly 2¢”, “bottom price”")
        expect("Lowe's stage ladder ends at the bottom price", GuideContent.lowesStages.last?.name == "Bottom price" && GuideContent.lowesStages.allSatisfy { $0.timing.isEmpty }, "no timing, last stage “Bottom price”")
        expect("the Lowe's page draws no stage ladder", GuideContent.topic("lowes")?.blocks.contains { if case .stages = $0 { true } else { false } } == false, "no stages block")
        expect("the Lowe's page says the stages are Home Depot's", text(of: "lowes").contains("The markdown stages and the timing in this guide are Home Depot's."), "stated")
        expect("stage ids match the tag reader's", Retailer.allCases.allSatisfy { GuideContent.stages(for: $0).map(\.id) == MarkdownStage.allCases.filter { $0 != .unknown }.map(\.rawValue) }, "early, middle, late, penny for both retailers")
        expect("Home Depot's late stage is 7 to 13 weeks after the tag date", GuideContent.homeDepotStages.first { $0.id == "late" }?.timing == "About 7 to 13 weeks after the tag date", "late stage timing")
        // Decision 6: the independence statement.
        let sentence = "CentSeeker is not affiliated with, endorsed by or sponsored by The Home Depot, Lowe's or PennyCentral."
        expect("the not-affiliated sentence is the standard one", GuideContent.notAffiliated == sentence, GuideContent.notAffiliated)
        report("no other wording of it", all.filter { $0.text.localizedCaseInsensitiveContains("affiliat") && !$0.text.contains(sentence) }.map { "[\($0.place)] \($0.text)" })
        expect("it is on the first screen and on every page", GuideContent.methodFooter.contains(sentence) && GuideContent.topicFootnote.contains(sentence), "method footer and page footnote")
        // The Facebook group.
        let group = GuideContent.links.first { $0.url == GuideContent.groupURL }
        expect("the Facebook group is labelled unofficial", group?.title == "Shoppers' Facebook group" && group?.detail == "Unofficial. Not run by Home Depot.", "\(group?.title ?? "missing") | \(group?.detail ?? "no detail")")
        report("no link is titled with a retailer's name", GuideContent.links.filter { $0.title.contains("Home Depot") || $0.title.contains("Lowe's") }.map(\.title))
        // Structure.
        let ids = GuideContent.topics.map(\.id)
        expect("topic ids are unique", Set(ids).count == ids.count, ids.joined(separator: " "))
        expect("the page the tag result links to exists", GuideContent.topic("tags") != nil, "tags")
        for id in ["clearance", "tags", "finding", "evidence", "timing"] {
            expect("teaches [\(id)]", GuideContent.topic(id) != nil, GuideContent.topic(id)?.title ?? "missing")
        }
        expect("the stages are drawn on the clearance page", GuideContent.topic("clearance")?.blocks.contains(.stages(.homeDepot)) == true, "stages block")
        let symbols = GuideContent.topics.map(\.symbol) + GuideContent.links.map(\.symbol) + ["info.circle"]
        report("every symbol exists", symbols.filter { UIImage(systemName: $0) == nil }, detail: "\(symbols.count) symbols")
        // The checklist, and a tick stored by an earlier build.
        let itemIDs = GuideContent.checklist.flatMap(\.items).map(\.id)
        expect("checklist ids are unique", Set(itemIDs).count == itemIDs.count, itemIDs.joined(separator: " "))
        report("the stay-quiet, cover-the-code and go-back-for-the-rest items are gone", itemIDs.filter { ["aisle.quiet", "register.qr", "register.result"].contains($0) })
        let old = GuideContent.checklistDone(from: "aisle.quiet,register.qr,register.result,before.list,nonsense")
        expect("a stored value from the earlier checklist still loads", old == ["before.list"], "aisle.quiet,register.qr,register.result,before.list,nonsense -> \(old.sorted())")
        expect("an empty stored value loads", GuideContent.checklistDone(from: "").isEmpty, "empty")
        // The guide's week examples against the tracker's own count.
        let now = Date.now
        func weeks(_ days: Int) -> Int? {
            Calendar.current.date(byAdding: .day, value: -days, to: now).flatMap { PennyWindow(tagDate: $0) }?.weeksElapsed(now: now)
        }
        expect("63 days is 9 weeks, as the guide says", weeks(63) == 9, "weeksElapsed \(weeks(63).map(String.init) ?? "nil")")
        expect("6 days is under a week, as the guide says", weeks(6) == 0, "weeksElapsed \(weeks(6).map(String.init) ?? "nil")")
        expect("the late window starts 7 weeks after the tag date", PennyWindow.earlyDays == 49 && PennyWindow.lateDays == 91, "days \(PennyWindow.earlyDays) to \(PennyWindow.lateDays)")

        // For reading by eye: the longest sentences.
        let sentences = all.flatMap { line in
            line.text.split(whereSeparator: { ".:".contains($0) }).map { (line.place, $0.split(separator: " ").count, String($0).trimmingCharacters(in: .whitespaces)) }
        }.sorted { $0.1 > $1.1 }
        for sentence in sentences.prefix(5) {
            print("PF_GUIDE_CHECK info longest: \(sentence.1) words [\(sentence.0)] \(sentence.2)")
        }
        print("PF_GUIDE_CHECK done: \(passed) passed, \(failed) failed")
    }
}
#endif
