// Complication slots (must match the ids in resources/configs/watchface.xml)
module ComplicationLocation {
    enum Value {
        TOP1 = 1,    // outer slot above the time (the week bar by default)
        TOP2,        // inner slot above the time
        BOTTOM1,     // inner slot below the time
        BOTTOM2      // outer slot below the time
    }
}

// Watch face styles (must match the ids in resources/configs/watchface.xml)
module Styles {
    enum Value {
        NUMBERS = 1,
        PLAIN
    }
}
