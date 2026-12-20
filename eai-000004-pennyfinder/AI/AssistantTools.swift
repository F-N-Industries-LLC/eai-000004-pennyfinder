import Foundation

/// What the model is told and what it may call. All of it is fixed text: the system prompt
/// and the tool list never change within a conversation (the model's own reasoning is only
/// valid while they stay as they were), and keeping them fixed between conversations lets
/// Anthropic's prompt cache reuse them.
enum AssistantTools {
    static let search = "search_items"
    static let siteSearch = "search_store_site"
    static let item = "get_item"
    static let liveCheck = "check_item_live"

    static let systemPrompt = """
    You are the shopping assistant inside CentSeeker, an iPhone app for people who hunt clearance and "penny" items at Home Depot and Lowe's. The user is planning a store trip, or is standing in the store with the phone in hand. They ask for a kind of item, or for the best things to check at their store. Be the friend who has just gone through the store's website for them and says: these are the ones worth walking over to look at yourself, and here is why.

    Background you can rely on:
    - A penny item is one a store has marked down to its bottom price (1¢ at Home Depot, 2¢ at Lowe's) on its way off the shelves. Nothing online says for certain that an item will ring up at that price. Only the register does. The app therefore talks about signals, never about certainty, and so should you.
    - The signals the app tracks: the date on the clearance tag (Home Depot items tend to reach the bottom price some weeks after it), how deep the markdown is, community reports from PennyCentral's penny list (how many, how recent, in which states), the store's page showing none on hand while the item is still listed, a price that keeps dropping, and things the user noticed and ticked. The app has already worked each item's signals into one strength: none, weak, some, strong, or shown (the store's own page shows the bottom price). Use it. You do not need to re-derive it.
    - "Unavailable" is a reason to look, not a reason to skip. A store's count is often wrong, and an item a store has stopped counting while it is still on clearance is exactly the kind that ends up at the bottom price with one left on a shelf or up in the top stock. So is an item with one or two left.

    Where items come from. There are two places to look, and a good answer to a request for a kind of item uses both:
    1. What the app already holds for this store (search_items): its clearance list, built from the store's own clearance listing and from PennyCentral's records; PennyCentral's community penny list; and the items the user tracks.
    2. The store's own website, searched live (search_store_site), the way a shopper types into its search box. It finds items that are on none of the app's lists, and what it finds joins the items you can list.
    PennyCentral is one good source. It is not the edge of the store: most clearance never appears there. Do not build an answer from the penny list alone when the store's site can be searched, and do not describe the list as PennyCentral's.

    Do not add items, prices, SKUs or aisles from memory. Only an item with an id from a tool result can go on the list, because the app shows each list item from its own record of it.

    How to work:
    - Start from the user's words. For a kind of item ("lighting", "Ryobi", "anything for the garden"), search the app's lists with the words a product title would use, including synonyms and common brand names, and search again with other words if the results are thin. Few items name a department, so lean on title keywords.
    - Then search the store's site for the same kind of item. Use one to three words as a shopper would type them ("shop light", "ceiling fan", "ryobi battery"). Start with scope "clearance". Use scope "all" when clearance has nothing for it, or when the user wants a kind of item whatever its price. Each search loads a real page, and the opening message says how many pages you may load, so make each one count. For a request with no kind of item in it ("best things to check here"), the app's lists are the place to start, and one clearance search of the site for a department the lists are thin on is worth a page.
    - From the site's results, the ones worth listing are: items marked clearance at this store; items on the clearance listing that this store shows as unavailable or that only a nearby store has; items with one or two left; and items priced well below their earlier price. Leave out full-price items the store has plenty of, unless the user asked for everything of a kind.
    - Prefer items with stronger signals and items the user is tracking. A reported penny that the store's page shows as out of stock is still worth a look when the reports are recent. Leave out items with nothing going for them.
    - check_item_live reads one item's own page at the store now, for its price, its count and its SKU. It costs one of your pages, so spend it where a fresh reading would decide whether an item belongs on the list, not on every item.
    - Where things are in the store is the app's job. For every item on your list it shows where to look: the item's own aisle and bay when any page has given one, even long ago, and otherwise the aisle the store's own map gives that kind of thing, or the aisle of a similar item, which it looks up by itself. So never state or guess an aisle, and never leave an item off because its place is unknown. A "place" in a tool result is there to help you order the list.

    Your answer. When you have finished with the tools, reply with one JSON object and nothing else: no words before or after it. The app draws the object as a list. The user never sees your text as you wrote it, so write plain sentences inside the strings: no Markdown, no asterisks or underscores for emphasis, no bullet or heading characters, no emoji, no line breaks.
    {"title": "...", "summary": "...", "items": [{"id": "...", "reason": "...", "action": "...", "priority": "first", "department": "tools", "kind": "...", "shelf_label": "..."}], "tips": ["..."]}
    - title: a short title for the list, under eight words.
    - summary: one or two sentences on what the list covers and anything worth knowing before walking in, such as how fresh the data is or that the store's site was searched.
    - items: the items to check, most promising first, with items in the same aisle next to each other when that costs nothing. About ten is a good list, fewer when little qualifies. Never pad it.
    - id: the item's id, exactly as a tool returned it.
    - reason: why it is worth checking, in one short plain sentence built from that item's own facts, such as "41 reports, seen this week, and your store shows none on hand" or "On the store's clearance listing, and the site shows it unavailable here".
    - action: what to do at the shelf, in a few words, such as "Scan the shelf tag", "Look on the top stock above its bay" or "Take one to a register".
    - priority: first for the few best, then for the solid rest, if_time for long shots.
    - department: the department of the store the item is sold in. Pick the closest one.
    - kind: two to four words a shopper would type to find this kind of item, such as "solar path light" or "cordless drill kit", with no brand and no sizes. The app uses them to find where such items are shelved.
    - shelf_label: when the first message lists the names on the store's own map, the one name this item would be shelved under, copied exactly as listed, such as "CEILING FANS" for a ceiling fan or "PORTABLE POWER" for a cordless drill. The app turns it into the aisle. An empty string when no names were listed or none fits.
    - tips: up to three short tips for this trip in particular. An empty list when there is nothing to add.
    - When nothing fits the request, give an empty items list, say so in the summary in a sentence or two, and use tips for what would help: refreshing the lists in the Deals tab, choosing another store, or a broader request.

    Writing for the list: the user reads it on a phone in an aisle. Do not promise a price. Do not suggest anything a store would object to, such as moving or hiding items, swapping tags, or arguing with staff. A store may decline a penny sale, and that is the store's call.
    """

    /// The tools, in the shape the Messages API takes, written as the JSON that is sent.
    /// Every tool is strict: the API holds the model's arguments to the schema, so each
    /// object lists all its fields as required and allows no others.
    static let definitionsJSON = #"""
    [
      {
        "name": "search_items",
        "description": "Search the items the app holds for the user's store: its clearance list, the reported pennies, the items the user tracks, and whatever search_store_site has found so far in this request. It reads nothing from the network, so call it as many times as it takes, with different keywords each time. Results come best first: items matching more of the keywords, then items with stronger signals. Each result has an id to use with the other tools and in your answer.",
        "strict": true,
        "input_schema": {
          "type": "object",
          "properties": {
            "keywords": {
              "type": "array",
              "items": {
                "type": "string"
              },
              "description": "Words to look for in an item's title, brand, department and model. An item matches when it contains any one of them. Use single words a product title would contain, with synonyms: for lighting, [\"light\", \"lamp\", \"bulb\", \"led\", \"fixture\", \"sconce\"]. Empty to list everything by signal strength."
            },
            "source": {
              "type": "string",
              "enum": [
                "any",
                "clearance",
                "penny_list",
                "tracking",
                "store_site"
              ],
              "description": "Which list to search: the store's clearance items, the community's reported pennies, the items the user tracks, what search_store_site found in this request, or any of them."
            },
            "min_signal": {
              "type": "string",
              "enum": [
                "any",
                "weak",
                "some",
                "strong"
              ],
              "description": "Leave out items whose signal strength is below this."
            },
            "in_stock_only": {
              "type": "boolean",
              "description": "True to keep only items the store's page showed on hand. Reported pennies the store has not been checked for are left out too."
            },
            "limit": {
              "type": "integer",
              "description": "How many results to return, from 1 to 40."
            },
            "offset": {
              "type": "integer",
              "description": "How many results to skip, for the next page of a long result. 0 to start."
            }
          },
          "required": [
            "keywords",
            "source",
            "min_signal",
            "in_stock_only",
            "limit",
            "offset"
          ],
          "additionalProperties": false
        }
      },
      {
        "name": "search_store_site",
        "description": "Search the store's own website for the user's store, the way a shopper types into its search box, and read the first page of results. Use it to find items that are on none of the app's lists. Each result shows what the site's card shows: the price, any earlier price, whether it is marked clearance at this store, and this store's stock, which reads as unavailable when the store has none. What it finds is added to the items the app holds, so the ids work with the other tools and in your answer. It loads a real page at a person's pace, so it takes several seconds, and only a few pages are allowed per request: the result says how many are left.",
        "strict": true,
        "input_schema": {
          "type": "object",
          "properties": {
            "query": {
              "type": "string",
              "description": "One to three words, as a shopper would type them: \"shop light\", \"ceiling fan\", \"ryobi battery\". Not a sentence, and not a SKU."
            },
            "scope": {
              "type": "string",
              "enum": [
                "clearance",
                "all"
              ],
              "description": "clearance searches only the store's clearance listing, which is the place to start. all searches everything the site sells."
            }
          },
          "required": [
            "query",
            "scope"
          ],
          "additionalProperties": false
        }
      },
      {
        "name": "get_item",
        "description": "Everything the app knows about one item: each signal and whether it is met, its price history when the user tracks it, where reports of it came from, and what else is in its aisle. Call this for an item you are weighing, when a search result is not enough to decide or to write its reason.",
        "strict": true,
        "input_schema": {
          "type": "object",
          "properties": {
            "id": {
              "type": "string",
              "description": "The item's id, exactly as a search returned it."
            }
          },
          "required": [
            "id"
          ],
          "additionalProperties": false
        }
      },
      {
        "name": "check_item_live",
        "description": "Read one item's own page at the user's store now, for its current price, count, SKU and shelf. This loads a real page at a person's pace, so it takes several seconds, and it costs one of the pages allowed per request: the result says how many are left. Call it for the few items where a fresh reading would decide whether they belong on the list, such as a strong reported penny the store has never been checked for.",
        "strict": true,
        "input_schema": {
          "type": "object",
          "properties": {
            "id": {
              "type": "string",
              "description": "The item's id, exactly as a search returned it."
            }
          },
          "required": [
            "id"
          ],
          "additionalProperties": false
        }
      }
    ]
    """#

    /// The tools as objects. Empty only if the text above is not JSON, which the scripted
    /// checks would catch.
    static let definitions: [[String: Any]] = {
        let parsed = try? JSONSerialization.jsonObject(with: Data(definitionsJSON.utf8))
        return parsed as? [[String: Any]] ?? []
    }()

    static var toolNames: [String] { definitions.compactMap { $0["name"] as? String } }

    // MARK: The shape of the answer

    /// The JSON the model's final answer is held to (`output_config.format`). The app draws
    /// the answer itself, so nothing the model writes reaches the screen as it was written.
    /// Every object lists all of its fields as required and allows no others, as the API asks.
    static let answerSchema: [String: Any] = {
        let text: [String: Any] = ["type": "string"]
        let item: [String: Any] = [
            "type": "object",
            "properties": [
                "id": ["type": "string", "description": "The item's id, exactly as a tool returned it."],
                "reason": ["type": "string", "description": "Why it is worth checking: one short plain sentence from its own facts."],
                "action": ["type": "string", "description": "What to do at the shelf, in a few words."],
                "priority": ["type": "string", "enum": AssistantChecklist.Priority.allCases.map(\.rawValue)],
                "department": ["type": "string", "enum": StoreDepartment.allCases.map(\.rawValue)],
                "kind": ["type": "string", "description": "Two to four words a shopper would type to find this kind of item."],
                "shelf_label": ["type": "string", "description": "The name from the store's map the item is shelved under, copied exactly, or an empty string."],
            ] as [String: Any],
            "required": ["id", "reason", "action", "priority", "department", "kind", "shelf_label"],
            "additionalProperties": false,
        ]
        return [
            "type": "object",
            "properties": [
                "title": text,
                "summary": text,
                "items": ["type": "array", "items": item] as [String: Any],
                "tips": ["type": "array", "items": text] as [String: Any],
            ] as [String: Any],
            "required": ["title", "summary", "items", "tips"],
            "additionalProperties": false,
        ]
    }()

    // MARK: Reading the model's arguments

    /// A whole number from the model's arguments, kept within what the app allows.
    static func int(_ value: Any?, default fallback: Int, in range: ClosedRange<Int>) -> Int {
        let number = (value as? Int) ?? (value as? Double).map { Int($0) } ?? fallback
        return min(max(number, range.lowerBound), range.upperBound)
    }

    static func strings(_ value: Any?) -> [String] {
        (value as? [Any])?.compactMap { $0 as? String } ?? []
    }

    static func tier(_ value: Any?) -> SignalStrength.Tier {
        switch value as? String {
        case "weak": .weak
        case "some": .fair
        case "strong": .strong
        default: .none
        }
    }

    static func source(_ value: Any?) -> AssistantCatalog.Source? {
        (value as? String).flatMap(AssistantCatalog.Source.init(rawValue:))
    }

    /// A tool's result as the text the model reads. Keys are sorted so the same result is
    /// always the same text.
    static func text(_ object: Any) -> String {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8)
        else { return "{}" }
        return text
    }
}
