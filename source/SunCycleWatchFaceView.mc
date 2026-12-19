import Toybox.Application;
import Toybox.Application.Storage;
import Toybox.Application.WatchFaceConfig;
import Toybox.Complications;
import Toybox.Graphics;
import Toybox.Lang;
import Toybox.Math;
import Toybox.Position;
import Toybox.System;
import Toybox.Time;
import Toybox.Time.Gregorian;
import Toybox.Weather;
import Toybox.WatchUi;
import Toybox.Application.Storage;

// 24-hour dial: noon at the top, midnight at the bottom, hours run clockwise.
// Ring from dark to bright: night -> nautical twilight -> civil twilight -> day.
class SunCycleWatchFaceView extends WatchUi.WatchFace {

    // Colours (24-bit RGB)
    private const COL_NIGHT = 0x2A3A75;   // night
    private const COL_NAUT  = 0x4A8CD6;   // nautical twilight (sun 6-12 deg below horizon)
    private const COL_CIVIL = 0xE0703A;   // civil twilight (sun 0-6 deg below horizon)
    private const COL_DAY   = 0xFFC21A;   // daylight
    private const COL_TICK  = 0x8A8A8A;
    private const COL_TEXT  = 0xFFFFFF;

    // Fallback location if the watch has never had a GPS fix: Berlin
    private const DEFAULT_LAT = 52.52;
    private const DEFAULT_LON = 13.405;

    private const DEFAULT_ACCENT   = 0xFFFFFF;
    private const DEFAULT_DATA_COL  = 0xFFFFFF;

    private var _lowPower = false;
    private var _sunriseH = 6.0;    // local decimal hours
    private var _sunsetH  = 18.0;
    private var _dawn1H   = null;   // civil dawn   (null = does not happen today)
    private var _dusk1H   = null;   // civil dusk
    private var _dawn2H   = null;   // nautical dawn
    private var _dusk2H   = null;   // nautical dusk
    private var _sunKey   = -1;     // month*100+day for which the values were computed

    // --- hourly forecast (outer band): one entry per hour of the day, null = no data ---
    private var _fcTemp = new [24];       // temperature in Celsius
    private var _fcRain = new [24];       // precipitation chance in percent
    private var _fcTomorrow = new [24];   // true if that hour is tomorrow's (shown dimmed)
    private var _fcMin = -1;             // hour with the lowest forecast temperature
    private var _fcMax = -1;             // hour with the highest forecast temperature
    private var _fcKey  = -1;             // day, hour and minute of the last refresh
    private const FC_KEY = "fc";

    private const KEEP_PAST_HOURS = 6;        // how many past hours stay on the band
    private var _fcTime = new [24];           // epoch seconds of the hour each slot belongs to

    // --- native watch face editor state ---
    private var _editMode as Boolean = false;          // launched by the on-device editor?
    private var _style as Number = Styles.NUMBERS;
    private var _accentColor as Number = DEFAULT_ACCENT;
    private var _complicationColor as Number = DEFAULT_DATA_COL;
    private var _selectedSlot as Number = 0;           // slot currently being edited (0 = none)
    private var _editingComplication as Boolean = false;

    // The four complication slots, same order everywhere:
    // 0 = TOP1 (outer top), 1 = TOP2 (inner top), 2 = BOTTOM1 (inner bottom), 3 = BOTTOM2 (outer bottom)
    private var _slotIds as Array<Complications.Id?> = [ null, null, null, null ];   // null = empty
    private var _slotDrawables as Array<ComplicationDrawable> = [];

    function initialize(editMode as Boolean) {
        WatchFace.initialize();
        _editMode = editMode;
        loadForecast();
    }

    // Create the complication drawables and read the saved editor settings.
    function onLayout(dc as Dc) as Void {
        var cx = dc.getWidth() / 2;
        var cy = dc.getHeight() / 2;

        // Four slots, mirrored around the time. Per slot: id, default type, centre offset, box size.
        var locations = [ ComplicationLocation.TOP1, ComplicationLocation.TOP2,
                          ComplicationLocation.BOTTOM1, ComplicationLocation.BOTTOM2 ];
        var offsetsY  = [ -110, -68, 68, 110 ];
        var boxW      = [ 170, 150, 150, 170 ];
        var boxH      = [ 36, 64, 64, 36 ];

        _slotDrawables = [];
        for (var i = 0; i < 4; i++) {
            var d = new ComplicationDrawable({
                :identifier => "Complication" + locations[i].toString(),
                :centerX => cx, :centerY => cy + offsetsY[i],
                :boxW => boxW[i], :boxH => boxH[i],
                :dialX => cx, :dialY => cy,
                :color => DEFAULT_DATA_COL });
            d.setHint(_editMode);
            _slotDrawables.add(d);
        }

        // Types come from the editor settings (defaults are marked in watchface.xml)
        var settings = WatchFaceConfig.getSettings(null);
        if (settings != null) {
            updateConfiguration(settings, null);
        }

        // Live updates only on the real watch face; the editor just needs a snapshot.
        if (!_editMode) {
            for (var i = 0; i < 4; i++) {
                subscribeSlot(i);
            }
            Complications.registerComplicationChangeCallback(method(:onComplicationChange));
        }
    }

    // Called by the delegate when the user changes something in the on-device editor.
    function updateConfiguration(config as WatchFaceConfig.Settings, editedType as WatchFaceConfigType?) as Void {
        var styleId = config.styleId;
        _style = (styleId != null) ? styleId : Styles.NUMBERS;

        var accent = config.accentColor;
        if (accent != null && accent.color != null) {
            _accentColor = accent.color as Number;
        } else {
            _accentColor = DEFAULT_ACCENT;
        }

        var dataColor = config.complicationColor;
        if (dataColor != null && dataColor.color != null) {
            _complicationColor = dataColor.color as Number;
        } else {
            _complicationColor = DEFAULT_DATA_COL;
        }

        var list = config.complicationSettings;
        if (list != null) {
            for (var i = 0; i < list.size(); i++) {
                var slot = slotIndex(list[i].uniqueIdentifier);
                if (slot < 0) {
                    continue;
                }
                // null = the user picked "None": the slot stays empty
                _slotIds[slot] = list[i].complicationId;
                refreshSlot(slot);
                subscribeSlot(slot);
            }
        }

        _editingComplication = (editedType == WatchUi.WATCH_FACE_CONFIG_TYPE_COMPLICATION);
        WatchUi.requestUpdate();
    }

    // Complication value changed on the watch (e.g. steps went up).
    function onComplicationChange(id as Complications.Id) as Void {
        // independent checks: two slots may show the same data type
        for (var i = 0; i < 4; i++) {
            var slotId = _slotIds[i];
            if (slotId != null && id.equals(slotId)) {
                refreshSlot(i);
            }
        }
        WatchUi.requestUpdate();
    }

    // Slot index (0..3) of a ComplicationLocation, or -1
    private function slotIndex(location as Number?) as Number {
        if (location == null || location < ComplicationLocation.TOP1 || location > ComplicationLocation.BOTTOM2) {
            return -1;
        }
        return location - ComplicationLocation.TOP1;
    }

    // Empty slot ("None") = no id, or the invalid type.
    private function isEmptyId(id as Complications.Id?) as Boolean {
        return id == null || id.getType() == Complications.COMPLICATION_TYPE_INVALID;
    }

    // Reload the content of one slot from its complication id.
    private function refreshSlot(slot as Number) as Void {
        if (slot >= _slotDrawables.size()) { return; }   // layout has not run yet
        var drawable = _slotDrawables[slot];
        var id = _slotIds[slot];
        if (isEmptyId(id)) {
            drawable.clearContent();
        } else {
            updateComplicationText(drawable, id as Complications.Id);
        }
    }

    private function subscribeSlot(slot as Number) as Void {
        var id = _slotIds[slot];
        if (_editMode || isEmptyId(id)) {
            return;
        }
        try {
            Complications.subscribeToUpdates(id as Complications.Id);
        } catch (ex) {
            System.println("subscribe failed: " + ex.getErrorMessage());
        }
    }

    function updateComplicationText(drawable as ComplicationDrawable?, id as Complications.Id) as Void {
        if (drawable == null) {
            return;
        }
        try {
            var c = Complications.getComplication(id);
            var label = c.shortLabel;
            if (label == null) { label = c.longLabel; }
            if (label == null) { label = ""; }

            var raw = c.value;
            var type = id.getType();
            var valueText = formatValue(type, raw);
            var number = null;
            if (type == Complications.COMPLICATION_TYPE_BATTERY && raw instanceof Number) {
                number = raw;
                valueText = raw.toString() + "%";
            } else if (isWeatherType(type) && raw instanceof Number) {
                number = raw;   // weather condition, picks the icon
            }
            drawable.setContent(type, label, valueText, number);
        } catch (ex) {
            // type not available on this watch: show nothing
            System.println("complication error: " + ex.getErrorMessage());
            drawable.clearContent();
        }
    }

    private function isWeatherType(type as Number) as Boolean {
        return type == Complications.COMPLICATION_TYPE_CURRENT_WEATHER
            || type == Complications.COMPLICATION_TYPE_FORECAST_WEATHER_1DAY
            || type == Complications.COMPLICATION_TYPE_FORECAST_WEATHER_2DAY
            || type == Complications.COMPLICATION_TYPE_FORECAST_WEATHER_3DAY;
    }

    // Value as short text shown under the icon.
    private function formatValue(type as Number, value) as String {
        if (value == null) {
            return "--";
        }
        if (isWeatherType(type)) {
            return "";   // the icon is the information
        }
        if (type == Complications.COMPLICATION_TYPE_SUNRISE || type == Complications.COMPLICATION_TYPE_SUNSET) {
            var secs = value.toNumber();
            return (secs / 3600).format("%02d") + ":" + ((secs % 3600) / 60).format("%02d");
        }
        if (type == Complications.COMPLICATION_TYPE_CURRENT_TEMPERATURE) {
            return value.toNumber().toString() + "°";
        }
        if (type == Complications.COMPLICATION_TYPE_ALTITUDE) {
            return value.toNumber().toString() + "m";
        }
        if (type == Complications.COMPLICATION_TYPE_PULSE_OX || type == Complications.COMPLICATION_TYPE_SOLAR_INPUT) {
            return value.toNumber().toString() + "%";
        }
        if (value instanceof Float) {
            return value.toNumber().toString();
        }
        return value.toString();
    }

    // Which complication (if any) is at this screen position? Used by the delegate for taps.
    function getTappedComplication(x as Number, y as Number) as Number? {
        for (var i = 0; i < _slotDrawables.size(); i++) {
            if (_slotDrawables[i].containsPoint(x, y)) {
                return ComplicationLocation.TOP1 + i;
            }
        }
        return null;
    }

    // The system asks for the drawable of the complication the user selected in the editor.
    function getComplication(complication as ComplicationRef) as ComplicationDrawableRef or Null {
        var slot = slotIndex(complication.uniqueIdentifier);
        _editingComplication = true;
        WatchUi.requestUpdate();
        if (slot < 0 || slot >= _slotDrawables.size()) {
            return null;
        }
        _selectedSlot = ComplicationLocation.TOP1 + slot;
        var drawable = _slotDrawables[slot];
        return new WatchUi.ComplicationDrawableRef({
            :drawable => drawable,
            :boundingBox => drawable.getBoundingBox()
        });
    }

    function onEnterSleep() as Void {
        _lowPower = true;
        WatchUi.requestUpdate();
    }

    function onExitSleep() as Void {
        _lowPower = false;
        WatchUi.requestUpdate();
    }

    // True if the coldest or warmest label is drawn on top of hour number n
    private function coveredByTemp(n as Number) as Boolean {
        if (_fcMin < 0 || _fcMax < 0 || _fcMin == _fcMax) {
            return false;
        }
        return nearHour(n, _fcMin) || nearHour(n, _fcMax);
    }

    private function nearHour(n as Number, h as Number) as Boolean {
        var d = h + 0.5 - n;
        if (d < 0) { d = -d; }
        if (d > 12) { d = 24 - d; }
        return d <= 1.0;
    }

    // ---------------------------------------------------------------- helpers

    // Clock angle (degrees, clockwise from the top) for a decimal hour.
    // 12h -> 0 (top), 0h/24h -> 180 (bottom).
    private function clockDeg(hour) {
        return (hour / 24.0) * 360.0 + 180.0;
    }

    // Angle for dc.drawArc (degrees, counter-clockwise from 3 o'clock) for a decimal hour.
    private function arcDeg(hour) {
        var m = (90.0 - clockDeg(hour)).toNumber();
        return ((m % 360) + 360) % 360;
    }

    // Point on a circle around (cx, cy) at the given clock angle in degrees.
    private function pointAt(cx, cy, r, deg) {
        var rad = deg * Math.PI / 180.0;
        return [ cx + r * Math.sin(rad), cy - r * Math.cos(rad) ];
    }

    private function momentToHours(m) {
        var i = Gregorian.info(m, Time.FORMAT_SHORT);   // local time
        return i.hour + i.min / 60.0;
    }

    private function fmtHours(hour) {
        while (hour < 0) { hour += 24.0; }
        while (hour >= 24) { hour -= 24.0; }
        var h = hour.toNumber();
        var min = ((hour - h) * 60.0 + 0.5).toNumber();
        if (min >= 60) { h += 1; min = 0; }
        if (h >= 24) { h = 0; }
        return h.format("%02d") + ":" + min.format("%02d");
    }

    private function dayOfYear(info) {
        var cum = [ 0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334 ];
        var n = cum[info.month - 1] + info.day;
        var y = info.year;
        if (info.month > 2 && (y % 4 == 0) && ((y % 100 != 0) || (y % 400 == 0))) {
            n += 1;
        }
        return n;
    }

    // Hour angle (degrees) at which the sun is at elevation 'elev' (null if it never gets there).
    private function hourAngle(latRad, decl, elev) {
        var cosH = (Math.sin(elev * Math.PI / 180.0) - Math.sin(latRad) * Math.sin(decl))
                   / (Math.cos(latRad) * Math.cos(decl));
        if (cosH > 1.0 || cosH < -1.0) {
            return null;
        }
        return Math.acos(cosH) * 180.0 / Math.PI;
    }

    // Local time zone offset (incl. daylight saving) in minutes.
    private function tzOffsetMinutes(now) {
        var l = Gregorian.info(now, Time.FORMAT_SHORT);
        var u = Gregorian.utcInfo(now, Time.FORMAT_SHORT);
        var d = (l.hour * 60 + l.min) - (u.hour * 60 + u.min);
        while (d > 720)  { d -= 1440; }
        while (d < -720) { d += 1440; }
        return d;
    }

    // Local decimal hours [rising, setting] when the sun is at elevation 'elev' (degrees),
    // or null if that never happens on this day (polar day/night, no twilight, ...).
    // NOAA solar position formulas, computed for local solar noon.
    private function solarEvents(latDeg, lonDeg, n, elev, offMin) {
        var g = 2.0 * Math.PI / 365.0 * (n - 1);
        var eqt = 229.18 * (0.000075
                          + 0.001868 * Math.cos(g)       - 0.032077 * Math.sin(g)
                          - 0.014615 * Math.cos(2.0 * g) - 0.040849 * Math.sin(2.0 * g));
        var decl = 0.006918
                 - 0.399912 * Math.cos(g)       + 0.070257 * Math.sin(g)
                 - 0.006758 * Math.cos(2.0 * g) + 0.000907 * Math.sin(2.0 * g)
                 - 0.002697 * Math.cos(3.0 * g) + 0.00148  * Math.sin(3.0 * g);
        var h = hourAngle(latDeg * Math.PI / 180.0, decl, elev);
        if (h == null) {
            return null;
        }
        var rise = (720.0 - 4.0 * (lonDeg + h) - eqt + offMin) / 60.0;
        var set  = (720.0 - 4.0 * (lonDeg - h) - eqt + offMin) / 60.0;
        while (rise < 0)   { rise += 24.0; }
        while (rise >= 24) { rise -= 24.0; }
        while (set < 0)    { set += 24.0; }
        while (set >= 24)  { set -= 24.0; }
        return [ rise, set ];
    }

    // Hours between sunrise/sunset (sun at -0.833 deg) and the moment the sun is at
    // 'elev' degrees (e.g. -6 civil, -12 nautical). null if it never gets that low today.
    private function twilightDelta(latDeg, n, elev) {
        var g = 2.0 * Math.PI / 365.0 * (n - 1);
        var decl = 0.006918
                 - 0.399912 * Math.cos(g)       + 0.070257 * Math.sin(g)
                 - 0.006758 * Math.cos(2.0 * g) + 0.000907 * Math.sin(2.0 * g)
                 - 0.002697 * Math.cos(3.0 * g) + 0.00148  * Math.sin(3.0 * g);
        var latRad = latDeg * Math.PI / 180.0;
        var h0 = hourAngle(latRad, decl, -0.833);
        var h1 = hourAngle(latRad, decl, elev);
        if (h0 == null || h1 == null) {
            return null;
        }
        return (h1 - h0) / 15.0;
    }

    // Last known position, remembered in storage; Berlin if we have nothing yet.
    private function getLocation() {
        var info = Position.getInfo();
        if (info != null && info.position != null && info.accuracy != Position.QUALITY_NOT_AVAILABLE) {
            var d = info.position.toDegrees();
            Storage.setValue("lat", d[0]);
            Storage.setValue("lon", d[1]);
            return info.position;
        }
        var lat = Storage.getValue("lat");
        var lon = Storage.getValue("lon");
        if (lat == null || lon == null) {
            lat = DEFAULT_LAT;
            lon = DEFAULT_LON;
        }
        return new Position.Location({ :latitude => lat, :longitude => lon, :format => :degrees });
    }

    // Recompute sunrise/sunset/twilight once per day.
    private function updateSun() {
        var now = Time.now();
        var today = Gregorian.info(now, Time.FORMAT_SHORT);
        var key = today.month * 100 + today.day;
        if (key == _sunKey) {
            return;
        }
        var loc = getLocation();
        var sr = Weather.getSunrise(loc, now);
        var ss = Weather.getSunset(loc, now);
        if (sr == null || ss == null) {
            return;
        }
        _sunriseH = momentToHours(sr);
        _sunsetH  = momentToHours(ss);

        var latDeg = loc.toDegrees()[0];
        var n = dayOfYear(today);
        var civil = twilightDelta(latDeg, n, -6.0);
        var naut  = twilightDelta(latDeg, n, -12.0);
        _dawn1H = (civil == null) ? null : _sunriseH - civil;
        _dusk1H = (civil == null) ? null : _sunsetH + civil;
        _dawn2H = (naut == null)  ? null : _sunriseH - naut;
        _dusk2H = (naut == null)  ? null : _sunsetH + naut;
        _sunKey = key;
    }

    // "Now" marker: a thin white bar across the ring, slightly longer than the ring is wide,
    // with a black outline so it shows on every ring colour.
    private function drawNowMarker(dc as Dc, cx as Number, cy as Number, R as Number, deg as Numeric) as Void {
        var a = pointAt(cx, cy, R - 10, deg);
        var b = pointAt(cx, cy, R + 10, deg);
        if (_lowPower) {
            dc.setPenWidth(3);
            dc.setColor(COL_TEXT, Graphics.COLOR_TRANSPARENT);
            dc.drawLine(a[0], a[1], b[0], b[1]);
            return;
        }
        var a2 = pointAt(cx, cy, R - 11.5, deg);
        var b2 = pointAt(cx, cy, R + 11.5, deg);
        dc.setPenWidth(9);
        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_TRANSPARENT);
        dc.drawLine(a2[0], a2[1], b2[0], b2[1]);
        dc.setPenWidth(5);
        dc.setColor(COL_TEXT, Graphics.COLOR_TRANSPARENT);
        dc.drawLine(a[0], a[1], b[0], b[1]);
    }

    // Restore the forecast cache after the face was restarted.
    private function loadForecast() as Void {
        try {
            var s = Storage.getValue(FC_KEY);
            if (s instanceof Dictionary) {
                var t = s["t"];
                var r = s["r"];
                var e = s["e"];
                if (t instanceof Array && r instanceof Array && e instanceof Array
                        && t.size() == 24 && r.size() == 24 && e.size() == 24) {
                    _fcTemp = t;
                    _fcRain = r;
                    _fcTime = e;
                }
            }
        } catch (ex) {
            System.println("forecast load failed: " + ex.getErrorMessage());
        }
    }

    private function saveForecast() as Void {
        try {
            Storage.setValue(FC_KEY, { "t" => _fcTemp, "r" => _fcRain, "e" => _fcTime });
        } catch (ex) {
            System.println("forecast save failed: " + ex.getErrorMessage());
        }
    }

    // Reads the hourly forecast (at most once per minute). Old hours are kept for KEEP_PAST_HOURS,
    // so the band also shows the last few hours behind the "now" bar.
    private function updateForecast() as Void {
        var now = Time.now();
        var nowSec = now.value();
        var today = Gregorian.info(now, Time.FORMAT_SHORT);
        var key = (today.day * 100 + today.hour) * 100 + today.min;
        var changed = false;
        if (key == _fcKey) {
            return;
        }
        _fcKey = key;

        // 1. drop hours older than KEEP_PAST_HOURS
        var oldest = nowSec - (nowSec % 3600) - KEEP_PAST_HOURS * 3600;
        for (var h = 0; h < 24; h++) {
            if (_fcTemp[h] != null && _fcTime[h] < oldest) {
                _fcTemp[h] = null;
                _fcRain[h] = 0;
                changed = true;
            }
        }

        // 2. add / refresh the hours the watch currently has
        var list = Weather.getHourlyForecast();
        if (list != null) {
            for (var i = 0; i < list.size(); i++) {
                var f = list[i];
                var t = f.forecastTime;
                var temp = f.temperature;
                if (t == null || temp == null) {
                    continue;
                }
                var h = Gregorian.info(t, Time.FORMAT_SHORT).hour;   // local hour of day
                var pc = f.precipitationChance;
                var newTemp = temp.toFloat();
                var newRain = (pc == null) ? 0 : pc;
                if (_fcTemp[h] != newTemp || _fcRain[h] != newRain || _fcTime[h] != t.value()) {
                    changed = true;
                }
                _fcTemp[h] = newTemp;
                _fcRain[h] = newRain;
                _fcTime[h] = t.value();
            }
            if (changed) {
                saveForecast();
            }
        }

        // 3. tomorrow flags and coldest / warmest hour over everything we hold
        _fcMin = -1;
        _fcMax = -1;
        var lo = 999.0;
        var hi = -999.0;
        for (var h = 0; h < 24; h++) {
            if (_fcTemp[h] == null) {
                _fcTomorrow[h] = false;
                continue;
            }
            var d = Gregorian.info(new Time.Moment(_fcTime[h]), Time.FORMAT_SHORT);
            _fcTomorrow[h] = (d.day != today.day);
            if (_fcTemp[h] < lo) { lo = _fcTemp[h]; _fcMin = h; }
            if (_fcTemp[h] > hi) { hi = _fcTemp[h]; _fcMax = h; }
        }
    }

    // Temperature (Celsius) -> colour: violet/blue (cold) ... green ... yellow ... orange/red (hot)
    private function tempColor(t as Numeric) as Number {
        // ice white, violet, deep blue, blue, light blue, teal, green, lime, yellow, orange, red, magenta, white
        var stops = [ -10.0, -5.0, -1.0, 3.0, 7.0, 11.0, 15.0, 19.0, 23.0, 27.0, 31.0, 35.0, 40.0 ];
        var cols  = [ 0xF0F8FF, 0x6A4CFF, 0x2A3FD0, 0x2D8CFF, 0x5CC8FF, 0x3FD0B0, 0x5ADB5A,
                      0xB5E04A, 0xFFC21A, 0xFF8A1A, 0xFF3B30, 0xFF3FB4, 0xFFFFFF ];
        if (t <= stops[0]) {
            return cols[0];
        }
        for (var i = 1; i < stops.size(); i++) {
            if (t <= stops[i]) {
                var f = (t - stops[i - 1]) / (stops[i] - stops[i - 1]);
                var c1 = cols[i - 1];
                var c2 = cols[i];
                var r = (((c1 >> 16) & 0xFF) + (((c2 >> 16) & 0xFF) - ((c1 >> 16) & 0xFF)) * f).toNumber();
                var g = (((c1 >> 8) & 0xFF) + (((c2 >> 8) & 0xFF) - ((c1 >> 8) & 0xFF)) * f).toNumber();
                var b = ((c1 & 0xFF) + ((c2 & 0xFF) - (c1 & 0xFF)) * f).toNumber();
                return (r << 16) | (g << 8) | b;
            }
        }
        return cols[cols.size() - 1];
    }

    private function dimColor(c as Number) as Number {
        return c;
        // var r = (((c >> 16) & 0xFF) * 0.45).toNumber();
        // var g = (((c >> 8) & 0xFF) * 0.45).toNumber();
        // var b = ((c & 0xFF) * 0.45).toNumber();
        // return (r << 16) | (g << 8) | b;
    }

    // Thin band outside the sun ring: temperature colour per hour (tomorrow's hours dimmed),
    // raindrops mark hours with a high chance of rain.
    private function drawForecast(dc as Dc, cx as Number, cy as Number, R as Number) as Void {
        var rb = R + 17;
        dc.setPenWidth(6);
        for (var h = 0; h < 24; h++) {
            var t = _fcTemp[h];
            if (t == null) {
                continue;
            }
            var col = tempColor(t);
            // Extremes (nearly white): thin violet edge for cold, pink edge for hot
            var edge = -1;
            if (t <= -9.0) {
                edge = 0x6A4CFF;
            } else if (t >= 38.0) {
                edge = 0xFF3FB4;
            }
            if (_fcTomorrow[h]) {
                col = dimColor(col);
                if (edge >= 0) {
                    edge = dimColor(edge);
                }
            }
            if (edge >= 0) {
                dc.setColor(edge, Graphics.COLOR_TRANSPARENT);
                dc.drawArc(cx, cy, rb, Graphics.ARC_CLOCKWISE, arcDeg(h), arcDeg(h + 1));
                dc.setPenWidth(3);
            }
            dc.setColor(col, Graphics.COLOR_TRANSPARENT);
            dc.drawArc(cx, cy, rb, Graphics.ARC_CLOCKWISE, arcDeg(h), arcDeg(h + 1));
            dc.setPenWidth(6);
        }
    }

    private function drawRain(dc as Dc, cx as Number, cy as Number, R as Number) as Void {
        var rb = R + 15;
        // Rain: a blue drop with a black outline for hours with >= 50% chance of rain
        // (bigger drop = very likely, >= 80%)
        for (var h = 0; h < 24; h++) {
            var rain = _fcRain[h];
            if (_fcTemp[h] == null || rain < 50) {
                continue;
            }
            var fill = _fcTomorrow[h] ? dimColor(0x40B8FF) : 0x40B8FF;
            drawDrop(dc, cx, cy, rb - 1, clockDeg(h + 0.5), (rain >= 80) ? 6.0 : 4.2, fill);
        }
    }

    // Coldest and warmest hour of the forecast as a small number just inside the ring.
    // Left out when it would sit on top of the 0/6/12/18 numbers.
    private function drawTempLabels(dc as Dc, cx as Number, cy as Number, R as Number) as Void {
        if (_fcMin < 0 || _fcMax < 0 || _fcMin == _fcMax) {
            return;
        }
        drawTempLabel(dc, cx, cy, R, _fcMin);
        drawTempLabel(dc, cx, cy, R, _fcMax);
    }

    private function drawTempLabel(dc as Dc, cx as Number, cy as Number, R as Number, h as Number) as Void {
        var txt = Math.round(_fcTemp[h]).toNumber().toString() + "°";
        var deg = clockDeg(h + 0.5);
        var sx = Math.sin(deg * Math.PI / 180.0);
        var cs = Math.cos(deg * Math.PI / 180.0);
        var d = dc.getTextDimensions(txt, Graphics.FONT_XTINY);
        var half = ((sx < 0) ? -sx : sx) * d[0] / 2.0 + ((cs < 0) ? -cs : cs) * d[1] / 2.0;
        var p = pointAt(cx, cy, R - 10 - half, deg);

        // warmest = red, coldest = blue (dimmed if the hour is tomorrow's)
        var col = (h == _fcMax) ? 0xFF5A4A : 0x4DA6FF;
        if (_fcTomorrow[h]) {
            col = dimColor(col);
        }

        // short line from the temperature band, across the ring, to the number
        var l1 = pointAt(cx, cy, R + 14, deg);
        var l2 = pointAt(cx, cy, R - 8, deg);
        dc.setPenWidth(4);
        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_TRANSPARENT);
        dc.drawLine(l1[0], l1[1], l2[0], l2[1]);
        dc.setPenWidth(2);
        dc.setColor(col, Graphics.COLOR_TRANSPARENT);
        dc.drawLine(l1[0], l1[1], l2[0], l2[1]);

        dc.drawText(p[0], p[1], Graphics.FONT_XTINY, txt,
                    Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
    }

    // Raindrop (circle + pointed tip, always pointing up on the screen) with a black outline.
    private function drawDrop(dc as Dc, cx as Number, cy as Number, rad as Numeric, deg as Numeric,
                              r as Numeric, fill as Number) as Void {
        var c = pointAt(cx, cy, rad, deg);
        for (var pass = 0; pass < 2; pass++) {
            var rr = (pass == 0) ? r + 2.2 : r;
            dc.setColor((pass == 0) ? Graphics.COLOR_BLACK : fill, Graphics.COLOR_TRANSPARENT);
            var tip = [ c[0], c[1] - rr * 1.9 ];
            var b1 = [ c[0] + rr * 0.9, c[1] - rr * 0.4 ];
            var b2 = [ c[0] - rr * 0.9, c[1] - rr * 0.4 ];
            dc.fillCircle(c[0], c[1], rr);
            dc.fillPolygon([ tip, b1, b2 ]);
        }
    }

    // Draw all complications; the one being edited is hidden so the editor can pulse it.
    private function drawComplications(dc as Dc) as Void {
        for (var i = 0; i < _slotDrawables.size(); i++) {
            var d = _slotDrawables[i];
            d.setColor(_complicationColor);
            d.setVisible(!(_editingComplication && _selectedSlot == ComplicationLocation.TOP1 + i));
            d.draw(dc);
            d.setVisible(true);   // visible again, so the editor can ask for it
        }
    }

    // ---------------------------------------------------------------- drawing

    function onUpdate(dc as Dc) as Void {
        var w  = dc.getWidth();
        var cx = w / 2;
        var cy = dc.getHeight() / 2;
        var R  = cx - 24;   // radius of the day/night ring

        dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_BLACK);
        dc.clear();

        updateSun();

        // Ring, painted from the outside in: night base, then nautical, civil and day arcs on top.
        dc.setPenWidth(_lowPower ? 2 : 14);
        dc.setColor(COL_NIGHT, Graphics.COLOR_TRANSPARENT);
        dc.drawCircle(cx, cy, R);
        if (_dawn2H != null && _dusk2H != null) {
            dc.setColor(COL_NAUT, Graphics.COLOR_TRANSPARENT);
            dc.drawArc(cx, cy, R, Graphics.ARC_CLOCKWISE, arcDeg(_dawn2H), arcDeg(_dusk2H));
        }
        if (_dawn1H != null && _dusk1H != null) {
            dc.setColor(COL_CIVIL, Graphics.COLOR_TRANSPARENT);
            dc.drawArc(cx, cy, R, Graphics.ARC_CLOCKWISE, arcDeg(_dawn1H), arcDeg(_dusk1H));
        }
        dc.setColor(COL_DAY, Graphics.COLOR_TRANSPARENT);
        dc.drawArc(cx, cy, R, Graphics.ARC_CLOCKWISE, arcDeg(_sunriseH), arcDeg(_sunsetH));

        // Hour ticks, drawn on top of the ring, each with a thin dark outline.
        for (var i = 0; i < 24; i++) {
            var deg = clockDeg(i);
            var p1 = pointAt(cx, cy, R + 6, deg);
            var p2 = pointAt(cx, cy, R - 6, deg);
            if (_lowPower) {
                dc.setPenWidth(1);
                dc.setColor(COL_TICK, Graphics.COLOR_TRANSPARENT);
                dc.drawLine(p1[0], p1[1], p2[0], p2[1]);
            } else {
                dc.setPenWidth(4);
                dc.setColor(Graphics.COLOR_BLACK, Graphics.COLOR_TRANSPARENT);
                dc.drawLine(p1[0], p1[1], p2[0], p2[1]);
                dc.setPenWidth(2);
                dc.setColor(COL_TICK, Graphics.COLOR_TRANSPARENT);
                dc.drawLine(p1[0], p1[1], p2[0], p2[1]);
            }
        }
        var labels = (_style == Styles.PLAIN) ? [] : [ 0, 3, 6, 9, 12, 15, 18, 21 ];
        for (var j = 0; j < labels.size(); j++) {
            dc.setColor(coveredByTemp(labels[j]) ? 0x404040 : COL_TICK, Graphics.COLOR_TRANSPARENT);
            var lp = pointAt(cx, cy, R - 30, clockDeg(labels[j]));
            dc.drawText(lp[0], lp[1], Graphics.FONT_XTINY, labels[j].toString(),
                        Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        }

        // Forecast band outside the ring (not in low-power mode)
        if (!_lowPower) {
            updateForecast();
            drawForecast(dc, cx, cy, R);
            drawTempLabels(dc, cx, cy, R);
            drawRain(dc, cx, cy, R);
        }

        // Current time: a small sun travelling along the ring
        var clock = System.getClockTime();
        var nowH = clock.hour + clock.min / 60.0;
        drawNowMarker(dc, cx, cy, R, clockDeg(nowH));

        // Digital time in the middle (24h) + date
        var timeStr = clock.hour.format("%02d") + ":" + clock.min.format("%02d");
        dc.setColor(_accentColor, Graphics.COLOR_TRANSPARENT);
        var timeFont = _lowPower ? Graphics.FONT_MEDIUM : Graphics.FONT_NUMBER_MILD;
        dc.drawText(cx, cy, timeFont, timeStr,
                    Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

        if (!_lowPower) {
            drawComplications(dc);
        }
    }
}
