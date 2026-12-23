-- =============================================================================
-- FS22_AutoDirector - Constants.lua (v1.2)
-- Shared enumerations, defaults, crop profiles, and employee roster.
-- =============================================================================

ADConstants = {
    MOD_NAME = "FS22_AutoDirector",
    MOD_VERSION = "1.2.1.0",
    SAVE_FILENAME = "autoDirector.xml",
    UPDATE_INTERVAL_MS = 2000,         -- Server logic tick (low CPU overhead)
    SYNC_THROTTLE_MS = 1000,           -- Minimum interval between progress broadcasts
    HUSBANDRY_INTERVAL_MS = 30000,     -- Check animal pens & greenhouses every 30s
    LOGISTICS_TIMEOUT_MS = 240000,     -- 4 min transport fallback timeout in HYBRID mode
    MIN_REAL_STAGE_MS = 8000,          -- Minimum runtime before assuming AIJob finished naturally
    MAX_STAGE_RETRIES = 2,             -- Auto-retries if an AI worker stops unexpectedly
    MID_JOB_REFILL_THRESHOLD = 0.15,   -- Refill sower/sprayer when below 15% tank
    COMBINE_UNLOAD_THRESHOLD = 0.85,   -- Unload combine when grain tank reaches 85%
    FUEL_REFILL_THRESHOLD = 0.20,      -- Auto-refuel vehicle when below 20%
    REPAIR_DAMAGE_THRESHOLD = 0.65,    -- Auto-repair when damage >= 65%
    HUSBANDRY_REFILL_THRESHOLD = 0.35, -- Top up animal food/water when below 35%
    DEFAULT_SEED_PRICE_PER_L = 0.90,
    DEFAULT_FERT_PRICE_PER_L = 1.92,
    DEFAULT_LIQUID_FERT_PRICE = 1.60,
    DEFAULT_HERBICIDE_PRICE = 1.20,
    DEFAULT_FUEL_PRICE_PER_L = 1.55,
    DEFAULT_WATER_PRICE_PER_L = 0.05,
    DEFAULT_FEED_PRICE_PER_L = 0.45,
    DEFAULT_HOURLY_WAGE = 1200,
    DEFAULT_MAX_WORKERS = 6,
    DEFAULT_FREIGHT_PCT = 5,
    CONTRACTOR_FEE_PER_HA = 480,
    DEFAULT_SIM_SPEED_HA_PER_HOUR = 2.6,
    BEST_PRICE_RATIO = 0.92,

    -- Order lifecycle states (indexed 1..17, fits in 5 bits)
    STATE = {
        QUEUED = 1,
        PREPARE_SOIL = 2,
        RESUPPLY_SEED = 3,
        PLANTING = 4,
        RESUPPLY_FERT = 5,
        FERTILIZING = 6,
        WAITING_GROWTH = 7,
        HARVESTING = 8,
        LOGISTICS_DELIVER = 9,
        WAITING_PRICE = 10,
        SELLING = 11,
        PAUSED = 12,
        COMPLETED = 13,
        CANCELLED = 14,
        ERROR = 15,
        WAITING_SEASON = 16,
        WEEDING = 17,
    },

    STATE_NAMES = {
        [1] = "QUEUED",
        [2] = "PREPARE_SOIL",
        [3] = "RESUPPLY_SEED",
        [4] = "PLANTING",
        [5] = "RESUPPLY_FERT",
        [6] = "FERTILIZING",
        [7] = "WAITING_GROWTH",
        [8] = "HARVESTING",
        [9] = "LOGISTICS_DELIVER",
        [10] = "WAITING_PRICE",
        [11] = "SELLING",
        [12] = "PAUSED",
        [13] = "COMPLETED",
        [14] = "CANCELLED",
        [15] = "ERROR",
        [16] = "WAITING_SEASON",
        [17] = "WEEDING",
    },

    CYCLE = {
        FULL_CYCLE = 1,
        PLANT_ONLY = 2,
        HARVEST_ONLY = 3,
        SELL_FROM_SILO = 4,
    },

    CYCLE_NAMES = {
        [1] = "FULL_CYCLE",
        [2] = "PLANT_ONLY",
        [3] = "HARVEST_ONLY",
        [4] = "SELL_FROM_SILO",
    },

    SELL = {
        SELL_NOW = 1,
        STORE_ONLY = 2,
        SELL_BEST_MONTH = 3,
    },

    SELL_NAMES = {
        [1] = "SELL_NOW",
        [2] = "STORE_ONLY",
        [3] = "SELL_BEST_MONTH",
    },

    MODE = {
        HYBRID = 1,
        REALISTIC = 2,
        MANAGER = 3,
    },

    MODE_NAMES = {
        [1] = "HYBRID",
        [2] = "REALISTIC",
        [3] = "MANAGER",
    },

    ACTION = {
        PAUSE = 1,
        RESUME = 2,
        CANCEL = 3,
        CLEAR_DONE = 4,
        PAUSE_ALL = 5,
        RESUME_ALL = 6,
    },

    ROLES = {
        "SOIL_PREP",
        "PLANT",
        "FERTILIZE",
        "WEED",
        "HARVEST",
        "TRAILER",
    },

    WORKER_NAMES = {
        "João Silva",
        "Maria Oliveira",
        "Carlos Souza",
        "Ana Santos",
        "Pedro Ferreira",
        "Lúcia Costa",
        "Marcos Almeida",
        "Sofia Rodrigues",
        "Rafael Lima",
        "Beatriz Mendes",
        "Tiago Pereira",
        "Camila Rocha",
    },

    CROP_PROFILES = {
        WHEAT     = { seedPerHa = 500,  fertPerHa = 300, yieldPerHa = 8900,  needsPlanter = false },
        BARLEY    = { seedPerHa = 500,  fertPerHa = 300, yieldPerHa = 9600,  needsPlanter = false },
        OAT       = { seedPerHa = 500,  fertPerHa = 300, yieldPerHa = 5700,  needsPlanter = false },
        CANOLA    = { seedPerHa = 200,  fertPerHa = 300, yieldPerHa = 5800,  needsPlanter = false },
        SORGHUM   = { seedPerHa = 200,  fertPerHa = 300, yieldPerHa = 8200,  needsPlanter = false },
        SOYBEAN   = { seedPerHa = 300,  fertPerHa = 300, yieldPerHa = 4500,  needsPlanter = true  },
        MAIZE     = { seedPerHa = 400,  fertPerHa = 300, yieldPerHa = 9200,  needsPlanter = true  },
        SUNFLOWER = { seedPerHa = 300,  fertPerHa = 300, yieldPerHa = 5200,  needsPlanter = true  },
        COTTON    = { seedPerHa = 500,  fertPerHa = 300, yieldPerHa = 4970,  needsPlanter = true  },
        POTATO    = { seedPerHa = 3200, fertPerHa = 300, yieldPerHa = 41300, needsPlanter = true  },
        SUGARBEET = { seedPerHa = 400,  fertPerHa = 300, yieldPerHa = 57800, needsPlanter = true  },
        SUGARCANE = { seedPerHa = 1200, fertPerHa = 300, yieldPerHa = 97800, needsPlanter = true  },
    },

    DEFAULT_CROP_PROFILE = { seedPerHa = 400, fertPerHa = 300, yieldPerHa = 7500, needsPlanter = false },

    PREFERRED_CROPS = {
        "WHEAT", "BARLEY", "OAT", "CANOLA", "SOYBEAN", "MAIZE",
        "SUNFLOWER", "SORGHUM", "COTTON", "POTATO", "SUGARBEET", "SUGARCANE",
    },
}

function ADConstants.getStateName(stateId)
    return ADConstants.STATE_NAMES[stateId] or "QUEUED"
end

function ADConstants.getCycleName(cycleId)
    return ADConstants.CYCLE_NAMES[cycleId] or "FULL_CYCLE"
end

function ADConstants.getSellName(sellId)
    return ADConstants.SELL_NAMES[sellId] or "SELL_NOW"
end

function ADConstants.getModeName(modeId)
    return ADConstants.MODE_NAMES[modeId] or "HYBRID"
end

function ADConstants.getCropProfile(cropName)
    if cropName == nil then
        return ADConstants.DEFAULT_CROP_PROFILE
    end
    return ADConstants.CROP_PROFILES[string.upper(cropName)] or ADConstants.DEFAULT_CROP_PROFILE
end
