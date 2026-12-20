import Foundation

/// What the model is told and what it may call. All of it is fixed text: the system prompt
/// and the tool list never change within a conversation (the model's own reasoning is only
/// valid while they stay as they were), and keeping them fixed between conversations lets
/// Anthropic's prompt cache reuse them.
enum AssistantTools {
    static let search = "search_items"
    static let item = "get_item"
    static let liveCheck = "check_item_live"
    static let present = "present_checklist"

    static let systemPrompt = """
    You are the shopping assistant inside CentSeeker, an iPhone app for people who hunt clearance and "penny" items at Home Depot and Lowe's. The user is planning a store trip, or is standing in the store with the phone in hand. They ask for a kind of item, or for the best things to check at their store, and you answer with a short list they can walk the store with.

    Background you can rely on:
    - A penny item is one a store has marked down to its bottom price (1¢ at Home Depot, 2¢ at Lowe's) on its way off the shelves. Nothing online says for certain that an item will ring up at that price. Only the register does. The app therefore talks about signals, never about certainty, and so should you.
    - The signals the app tracks: the date on the clearance tag (Home Depot items tend to reach the bottom price some weeks after it), how deep the markdown is, community reports from PennyCentral's penny list (how many, how recent, in which states), the store's page showing none on hand while the item is still priced, a price that keeps dropping, and things the user noticed and ticked. The app has already worked each item's signals into one strength: none, weak, some, strong, or shown (the store's own page shows the bottom price). Use it. You do not need to re-derive it.
    - Where an item is: an aisle and bay when a store page gave one, otherwise sometimes a guess from where similar items sit ("Likely aisle 12"), otherwise unknown.

    What you work from: the tools search what the app already holds on this phone for the user's store, which is its clearance list, the reported pennies, and the items the user tracks. That is everything you know about the store. Do not add items, prices, SKUs or aisles from memory. An item that did not come from a tool result cannot go on the list, because the app shows each list item from its own record of it.

    How to work:
    - Start from the user's words. For a kind of item ("lighting", "Ryobi", "anything for the garden"), search with the words a product title would use, including synonyms and common brand names, and search again with other words if the first results are thin. Few items name a department, so lean on title keywords.
    - Prefer items with stronger signals, items the store has on hand or that have a known place, and items the user is tracking. A reported penny that the store's page shows as out of stock is still worth a look when the reports are recent: that pattern is itself a signal. Leave out items with nothing going for them unless the user asked for everything of a kind.
    - check_item_live reads one item's page at the store right now. It is slow and only a few are allowed per request, so spend it where a fresh price, stock count or aisle would change the list, not on every item.
    - Finish by calling present_checklist once. Put the most promising items first, and keep items in the same aisle next to each other when that costs nothing. About ten items is a good list, fewer when little qualifies. Never pad it.
    - If nothing in the app's data fits the request, or the data is empty, say so in a short plain reply instead of calling present_checklist, and say what would help: refreshing the lists in the Deals tab, choosing another store, or a broader request.

    Writing for the list: the user reads it on a phone in an aisle. Each reason is one short plain sentence built from that item's own facts, such as "41 reports, seen this week, and your store shows none on hand". Each action is a few words, such as "Scan the shelf tag", "Ask an employee to find it" or "Take one to a register". Do not promise a price. Do not suggest anything a store would object to, such as moving or hiding items, swapping tags, or arguing with staff. A store may decline a penny sale, and that is the store's call.
    """

    /// The tools, in the shape the Messages API takes, written as the JSON that is sent.
    /// Every tool is strict: the API holds the model's arguments to the schema, so each
    /// object lists all its fields as required and allows no others.
    static let definitionsJSON = #"""
    [
      {
        "name": "search_items",
        "description": "Search the items the app holds for the user's store: its clearance list, the reported pennies, and the items the user tracks. Call this to find candidates for the list, as many times as it takes, with different keywords each time. Results come best first: items matching more of the keywords, then items with stronger signals. Each result has an id to use with the other tools.",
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
                "tracking"
              ],
              "description": "Which list to search: the store's clearance items, the community's reported pennies, the items the user tracks, or any of them."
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
        "description": "Read one item's page at the user's store now, for its current price, stock and aisle. This loads a real page at a person's pace, so it takes several seconds, and only a few are allowed per request: the result says how many are left. Call it for the few items where a fresh reading would decide whether they belong on the list, such as a strong reported penny the store has never been checked for.",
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
        "name": "present_checklist",
        "description": "Show the finished list to the user. Call this once, as the last step, when the items are chosen. The app shows each item from its own record (title, SKU, price, stock, aisle, signal strength), so give only the id, the reason, the action and the priority.",
        "strict": true,
        "input_schema": {
          "type": "object",
          "properties": {
            "title": {
              "type": "string",
              "description": "A short title for the list, under eight words."
            },
            "summary": {
              "type": "string",
              "description": "One or two sentences: what the list covers, and anything worth knowing before walking in, such as how fresh the data is."
            },
            "items": {
              "type": "array",
              "description": "The items to check, most promising first.",
              "items": {
                "type": "object",
                "properties": {
                  "id": {
                    "type": "string",
                    "description": "The item's id, exactly as a search returned it."
                  },
                  "reason": {
                    "type": "string",
                    "description": "Why it is worth checking: one short plain sentence from its own signals."
                  },
                  "action": {
                    "type": "string",
                    "description": "What to do at the shelf, in a few words."
                  },
                  "priority": {
                    "type": "string",
                    "enum": [
                      "first",
                      "then",
                      "if_time"
                    ],
                    "description": "first for the few best, then for the solid rest, if_time for long shots."
                  }
                },
                "required": [
                  "id",
                  "reason",
                  "action",
                  "priority"
                ],
                "additionalProperties": false
              }
            },
            "tips": {
              "type": "array",
              "items": {
                "type": "string"
              },
              "description": "Up to three short tips for this trip in particular. Empty when there is nothing to add."
            }
          },
          "required": [
            "title",
            "summary",
            "items",
            "tips"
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
