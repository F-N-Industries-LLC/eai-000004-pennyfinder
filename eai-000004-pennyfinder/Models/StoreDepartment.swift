import Foundation

/// A department of a home-improvement store.
///
/// It is the coarsest answer to "where is it?": a store hangs a sign over every department,
/// so an item whose aisle no page gives can still be sent to the right part of the building.
/// The assistant names an item's department when it answers, and the app works one out by
/// itself from the item's title, its brand, or the department a source names.
enum StoreDepartment: String, CaseIterable, Codable, Sendable {
    case appliances
    case automotive
    case bath
    case buildingMaterials = "building_materials"
    case cleaning
    case decor
    case doorsWindows = "doors_windows"
    case electrical
    case flooring
    case garden = "lawn_garden"
    case hardware
    case heatingCooling = "heating_cooling"
    case kitchen
    case lighting = "lighting_fans"
    case lumber
    case outdoorLiving = "outdoor_living"
    case outdoorPower = "outdoor_power"
    case paint
    case plumbing
    case seasonal = "seasonal_holiday"
    case smartHome = "smart_home"
    case storage
    case tools

    /// The name as a store's overhead sign would have it.
    var label: String {
        switch self {
        case .appliances: "Appliances"
        case .automotive: "Automotive"
        case .bath: "Bath"
        case .buildingMaterials: "Building materials"
        case .cleaning: "Cleaning"
        case .decor: "Home decor"
        case .doorsWindows: "Doors & windows"
        case .electrical: "Electrical"
        case .flooring: "Flooring"
        case .garden: "Garden center"
        case .hardware: "Hardware"
        case .heatingCooling: "Heating & cooling"
        case .kitchen: "Kitchen"
        case .lighting: "Lighting & fans"
        case .lumber: "Lumber"
        case .outdoorLiving: "Patio & grills"
        case .outdoorPower: "Outdoor power"
        case .paint: "Paint"
        case .plumbing: "Plumbing"
        case .seasonal: "Seasonal"
        case .smartHome: "Smart home"
        case .storage: "Storage"
        case .tools: "Tools"
        }
    }

    // MARK: Working it out

    /// Words in a source's own department name ("Outdoor Power Equipment", "Heating, Venting
    /// & Cooling"), most specific first, so "window treatments" is decor and not windows.
    private static let categoryWords: [(String, StoreDepartment)] = [
        ("outdoor power", .outdoorPower), ("window treatment", .decor), ("blind", .decor),
        ("ceiling fan", .lighting), ("light", .lighting), ("smart", .smartHome),
        ("holiday", .seasonal), ("christmas", .seasonal), ("seasonal", .seasonal), ("halloween", .seasonal),
        ("outdoor living", .outdoorLiving), ("patio", .outdoorLiving), ("grill", .outdoorLiving),
        ("appliance", .appliances), ("automotive", .automotive), ("bath", .bath),
        ("building", .buildingMaterials), ("clean", .cleaning), ("decor", .decor), ("furniture", .decor),
        ("door", .doorsWindows), ("window", .doorsWindows), ("electrical", .electrical),
        ("floor", .flooring), ("tile", .flooring), ("garden", .garden), ("lawn", .garden), ("outdoors", .garden),
        ("hardware", .hardware), ("heating", .heatingCooling), ("cooling", .heatingCooling),
        ("venting", .heatingCooling), ("hvac", .heatingCooling), ("kitchen", .kitchen),
        ("lumber", .lumber), ("paint", .paint), ("plumbing", .plumbing),
        ("storage", .storage), ("organization", .storage), ("tool", .tools),
    ]

    /// Words and short phrases a product title uses, by department. A phrase counts for more
    /// than a word, since "ceiling fan" says more than "fan".
    private static let titleWords: [StoreDepartment: [String]] = [
        .appliances: [
            "refrigerator", "fridge", "freezer", "dishwasher", "microwave", "cooktop", "wall oven", "gas range",
            "electric range", "washing machine", "front load washer", "top load washer", "dryer", "air fryer",
            "coffee maker", "blender", "toaster", "ice maker", "wine cooler", "range hood", "stand mixer",
        ],
        .automotive: [
            "motor oil", "wiper", "jump starter", "battery charger", "trailer", "hitch", "floor mat", "car wash",
            "antifreeze", "tire inflator", "tire", "automotive", "car charger",
        ],
        .bath: [
            "vanity", "toilet", "toilet seat", "bidet", "shower", "showerhead", "shower head", "bathtub", "tub",
            "bath fan", "exhaust fan", "towel bar", "towel ring", "medicine cabinet", "bathroom", "bath faucet",
            "shower door", "shower curtain", "grab bar", "faucet",
        ],
        .buildingMaterials: [
            "drywall", "insulation", "concrete", "cement", "roofing", "shingle", "gutter", "siding", "ladder",
            "step ladder", "extension ladder", "house wrap", "rebar", "joint compound", "plastic sheeting",
            "ceiling tile", "mortar", "scaffold",
        ],
        .cleaning: [
            "cleaner", "mop", "broom", "trash bag", "trash can", "detergent", "bleach", "sponge", "paper towel",
            "wipes", "air freshener", "bucket", "squeegee", "degreaser", "disinfectant", "laundry", "dustpan", "vacuum",
        ],
        .decor: [
            "curtain", "blinds", "roller shade", "cellular shade", "window treatment", "area rug", "rug", "mirror",
            "wall art", "picture frame", "pillow", "bedding", "wallpaper", "candle", "sofa", "accent chair",
            "dining table", "desk", "mattress", "dresser", "bar stool", "ottoman", "bookcase", "nightstand",
        ],
        .doorsWindows: [
            "door", "window", "storm door", "garage door", "screen door", "threshold", "weatherstrip",
            "window film", "skylight", "garage door opener", "door frame", "patio door",
        ],
        .electrical: [
            "wire", "outlet", "receptacle", "dimmer", "breaker", "extension cord", "power strip",
            "surge protector", "conduit", "junction box", "wall plate", "smoke detector", "smoke alarm",
            "carbon monoxide", "doorbell", "timer", "ev charger", "light switch", "switch", "batteries",
            "electrical", "cable", "usb",
        ],
        .flooring: [
            "flooring", "tile", "vinyl plank", "laminate", "hardwood", "carpet", "grout", "thinset",
            "underlayment", "transition strip", "floor tile", "wall tile", "mosaic",
        ],
        .garden: [
            "plant", "planter", "soil", "mulch", "fertilizer", "seed", "weed killer", "herbicide",
            "insecticide", "garden hose", "hose", "sprinkler", "watering can", "shovel", "rake", "pruner",
            "lopper", "shears", "trowel", "wheelbarrow", "raised bed", "garden", "lawn", "bird feeder",
            "landscape fabric", "edging", "stepping stone", "paver", "trellis", "mouse trap", "pest", "pot",
        ],
        .hardware: [
            "screw", "bolt", "washer", "anchor", "nails", "fastener", "hinge", "door knob", "knob", "deadbolt",
            "padlock", "lock", "chain", "rope", "hook", "bracket", "caster", "cabinet pull", "latch",
            "house number", "mailbox", "magnet", "zip tie", "cable tie", "bungee", "tie down", "tarp", "safe",
            "door stop", "handleset", "lever",
        ],
        .heatingCooling: [
            "heater", "space heater", "air conditioner", "portable ac", "window ac", "box fan", "tower fan",
            "pedestal fan", "air filter", "furnace filter", "humidifier", "dehumidifier", "thermostat",
            "fireplace", "wood stove", "register", "duct", "air purifier", "evaporative cooler", "mini split",
        ],
        .kitchen: [
            "kitchen faucet", "kitchen sink", "sink", "cabinet", "countertop", "backsplash", "garbage disposal",
            "disposal", "kitchen", "pantry", "cookware", "cutting board",
        ],
        .lighting: [
            "ceiling fan", "chandelier", "pendant", "sconce", "vanity light", "flush mount", "recessed",
            "track light", "lamp", "light fixture", "fixture", "lantern", "string light", "landscape light",
            "path light", "solar light", "flood light", "security light", "shop light", "under cabinet light",
            "light kit", "light bulb", "bulb", "led strip", "night light", "wall light", "post light", "light",
            "lighting", "led",
        ],
        .lumber: [
            "lumber", "plywood", "stud", "moulding", "molding", "trim", "deck board", "decking", "fence picket",
            "fence panel", "osb", "mdf", "shiplap", "baseboard", "board",
        ],
        .outdoorLiving: [
            "patio", "grill", "smoker", "fire pit", "umbrella", "adirondack", "gazebo", "pergola", "cushion",
            "hammock", "griddle", "charcoal", "pellet", "propane", "patio heater", "outdoor rug", "pool",
            "hot tub", "cooler", "outdoor dining", "chaise",
        ],
        .outdoorPower: [
            "mower", "lawn mower", "string trimmer", "trimmer line", "trimmer", "edger", "leaf blower", "blower",
            "chainsaw", "hedge trimmer", "pressure washer", "generator", "tiller", "snow blower",
            "log splitter", "pole saw", "zero turn", "riding mower",
        ],
        .paint: [
            "paint", "primer", "stain", "sealer", "caulk", "paint brush", "roller cover", "paint tray",
            "drop cloth", "painters tape", "spray paint", "wood filler", "spackle", "sandpaper", "adhesive",
            "glue", "epoxy", "varnish", "polyurethane", "paint sprayer", "sealant",
        ],
        .plumbing: [
            "pipe", "pvc", "pex", "fitting", "valve", "water heater", "sump pump", "pump", "drain",
            "supply line", "water filter", "water softener", "coupling", "elbow", "copper", "plumbing",
            "p trap", "hose bibb",
        ],
        .seasonal: [
            "christmas", "holiday", "halloween", "wreath", "garland", "ornament", "inflatable", "animatronic",
            "pumpkin", "easter", "patriotic", "stocking", "nutcracker", "christmas tree", "tree topper",
            "pre lit",
        ],
        .smartHome: [
            "smart plug", "smart lock", "smart home", "video doorbell", "security camera", "camera", "wifi",
            "wi fi", "smart", "google nest", "alexa",
        ],
        .storage: [
            "shelving", "storage rack", "tote", "storage bin", "storage cabinet", "garage storage", "closet",
            "closet organizer", "wire shelving", "storage container", "hanger", "pegboard", "garage cabinet",
            "moving box", "shed", "shelf",
        ],
        .tools: [
            "drill", "impact driver", "driver", "circular saw", "miter saw", "table saw", "reciprocating saw",
            "saw", "grinder", "sander", "router", "wrench", "ratchet", "socket", "pliers", "screwdriver",
            "hammer", "tool set", "tool kit", "combo kit", "multimeter", "tape measure", "chisel", "clamp",
            "vise", "tool bag", "tool box", "toolbox", "tool chest", "workbench", "compressor", "nailer",
            "stapler", "shop vac", "shop vacuum", "wet dry vac", "wet/dry", "drill bit", "bit set", "blade", "work light", "planer",
            "jigsaw", "oscillating", "rotary tool", "heat gun", "utility knife", "pry bar", "hex key",
            "flashlight", "headlamp", "level", "battery", "charger", "tool",
        ],
    ]

    /// Brands that sit almost wholly in one department, for a title that names no kind of
    /// item the table above knows.
    private static let brands: [String: StoreDepartment] = [
        "ryobi": .tools, "milwaukee": .tools, "dewalt": .tools, "makita": .tools, "ridgid": .tools, "husky": .tools,
        "dremel": .tools, "klein tools": .tools, "diablo": .tools, "irwin": .tools, "stanley": .tools,
        "hampton bay": .lighting, "progress lighting": .lighting, "philips": .lighting, "feit electric": .lighting,
        "ecosmart": .lighting, "commercial electric": .electrical, "leviton": .electrical, "lutron": .electrical,
        "southwire": .electrical, "eaton": .electrical, "square d": .electrical, "glacier bay": .bath,
        "kohler": .bath, "delta": .bath, "moen": .bath, "american standard": .bath, "behr": .paint,
        "kilz": .paint, "rust-oleum": .paint, "glidden": .paint, "ppg": .paint, "varathane": .paint,
        "minwax": .paint, "everbilt": .hardware, "defiant": .hardware, "kwikset": .hardware,
        "schlage": .hardware, "master lock": .hardware, "vigoro": .garden, "scotts": .garden,
        "miracle-gro": .garden, "ortho": .garden, "roundup": .garden, "toro": .outdoorPower,
        "ego": .outdoorPower, "echo": .outdoorPower, "husqvarna": .outdoorPower, "greenworks": .outdoorPower,
        "cub cadet": .outdoorPower, "weber": .outdoorLiving, "traeger": .outdoorLiving,
        "nexgrill": .outdoorLiving, "blackstone": .outdoorLiving, "lifeproof": .flooring,
        "trafficmaster": .flooring, "pergo": .flooring, "daltile": .flooring, "msi": .flooring,
        "whirlpool": .appliances, "frigidaire": .appliances, "maytag": .appliances, "samsung": .appliances,
        "lg": .appliances, "ge": .appliances, "home decorators collection": .decor, "stylewell": .decor,
        "ring": .smartHome, "wyze": .smartHome, "home accents holiday": .seasonal, "rubbermaid": .storage,
        "gladiator": .storage, "sterilite": .storage, "andersen": .doorsWindows, "jeld-wen": .doorsWindows,
        "masonite": .doorsWindows, "owens corning": .buildingMaterials, "quikrete": .buildingMaterials,
        "sakrete": .buildingMaterials, "werner": .buildingMaterials, "honeywell": .heatingCooling,
        "lasko": .heatingCooling, "filtrete": .heatingCooling, "rheem": .plumbing, "sharkbite": .plumbing,
        "oatey": .plumbing, "hdx": .cleaning,
    ]

    /// Letters and digits only, single spaces, with a space at each end, so a word can be
    /// looked for whole: " shop light " is in " led hanging shop light fixture ".
    private static func plain(_ text: String) -> String {
        var out = " "
        var gap = true
        for character in text.lowercased() {
            if character.isLetter || character.isNumber {
                out.append(character)
                gap = false
            } else if !gap {
                out.append(" ")
                gap = true
            }
        }
        return gap ? out : out + " "
    }

    /// The department a source's own name for it means, if it names one the app knows.
    static func named(_ category: String?) -> StoreDepartment? {
        guard let category = category?.nilIfBlank?.lowercased() else { return nil }
        return categoryWords.first { category.contains($0.0) }?.1
    }

    /// The department an item belongs to, as well as the app can tell: the one its source
    /// names, else the one its title's words point to, else the one its brand lives in.
    /// Nil when none of those says anything.
    static func guess(title: String, brand: String? = nil, category: String? = nil) -> StoreDepartment? {
        if let named = named(category) { return named }
        let text = plain(title)
        var best: (department: StoreDepartment, score: Int)?
        for department in allCases {
            var score = 0
            for phrase in titleWords[department] ?? [] {
                guard text.contains(" \(phrase) ") || text.contains(" \(phrase)s ") else { continue }
                score += phrase.contains(" ") ? 4 : 1
            }
            if score > (best?.score ?? 0) { best = (department, score) }
        }
        if let best { return best.department }
        if let brand = brand?.nilIfBlank?.lowercased(), let known = brands[brand] { return known }
        // A title usually opens with the brand.
        let opening = title.lowercased()
        return brands.first { opening.hasPrefix($0.key + " ") }?.value
    }
}
