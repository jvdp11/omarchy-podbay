function clean(value, limit) {
    return String(value == null ? "" : value)
        .replace(/[\u0000-\u001f\u007f-\u009f\u061c\u200b-\u200f\u202a-\u202e\u2066-\u2069]/g, "")
        .trim().slice(0, limit)
}

// For shared UI components whose text format the plugin does not own.
function shared(value, limit) {
    return clean(value, limit).replace(/[<>&]/g, function(c) {
        return { "<": "\uff1c", ">": "\uff1e", "&": "\uff06" }[c]
    })
}

function notificationTitle(value, limit) {
    var title = shared(value, limit) || "AirPods"
    // The notification helper reads options before its headline positional.
    return title.charAt(0) === "-" ? "AirPods \u00b7 " + title : title
}

function address(value) {
    var s = typeof value === "string" ? value : ""
    return /^(?:[0-9a-f]{2}:){5}[0-9a-f]{2}$/i.test(s) && s.length === 17 ? s.toUpperCase() : ""
}

function addresses(values) {
    if (!Array.isArray(values)) return []
    return values.slice(0, 128).map(address).filter(function(a, i, all) {
        return a && all.indexOf(a) === i
    }).slice(0, 32)
}

function seenTimes(value, now) {
    var out = {}
    if (!value || typeof value !== "object" || Array.isArray(value)) return out
    Object.keys(value).slice(0, 128).forEach(function(k) {
        var a = address(k), t = value[k]
        if (a && typeof t === "number" && Number.isFinite(t) && t > 0 && t <= now)
            out[a] = t
    })
    return out
}
