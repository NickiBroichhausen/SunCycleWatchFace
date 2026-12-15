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

// 24-hour dial: noon at the top, midnight at the bottom, hours run clockwise.
// Ring from dark to bright: night -> nautical twilight -> civil twilight -> day.
class SunCycleWatchFaceView extends WatchUi.WatchFace {

    // Colours (24-bit RGB)
    private const COL_NIGHT = 0x141E36;   // night
    private const COL_NAUT  = 0x2D5C9A;   // nautical twilight (sun 6-12 deg below horizon)
    private const COL_CIVIL = 0xE0703A;   // civil twilight (sun 0-6 deg below horizon)
    private const COL_DAY   = 0xFFC21A;   // daylight
    private const COL_TICK  = 0x8A8A8A;
    private const COL_TEXT  = 0xFFFFFF;

    // Fallback location if the watch has never had a GPS fix: Berlin
    private const DEFAULT_LAT = 52.52;
    private const DEFAULT_LON = 13.405;

    private const DEFAULT_ACCENT   = 0xFFC21A;
    private const DEFAULT_DATA_COL  = 0xFFFFFF;
    private const DEFAULT_TOP_TYPE    = Complications.COMPLICATION_TYPE_WEEKDAY_MONTHDAY;
    private const DEFAULT_BOTTOM_TYPE = Complications.COMPLICATION_TYPE_BATTERY;

    private var _lowPower = false;
    private var _sunriseH = 6.0;    // local decimal hours
    private var _sunsetH  = 18.0;
    private var _dawn1H   = null;   // civil dawn   (null = does not happen today)
    private var _dusk1H   = null;   // civil dusk
    private var _dawn2H   = null;   // nautical dawn
    private var _dusk2H   = null;   // nautical dusk
    private var _sunKey   = -1;     // month*100+day for which the values were computed

    // --- native watch face editor state ---
    private var _editMode as Boolean = false;          // launched by the on-device editor?
    private var _style as Number = Styles.NUMBERS;
    private var _accentColor as Number = DEFAULT_ACCENT;
    private var _complicationColor as Number = DEFAULT_DATA_COL;
    private var _topId as Complications.Id = new Complications.Id(DEFAULT_TOP_TYPE);
    private var _bottomId as Complications.Id = new Complications.Id(DEFAULT_BOTTOM_TYPE);
    private var _selectedId as Complications.Id?;      // complication currently being edited
    private var _editingComplication as Boolean = false;
    private var _topDrawable as ComplicationDrawable?;
    private var _bottomDrawable as ComplicationDrawable?;

    function initialize(editMode as Boolean) {
        WatchFace.initialize();
        _editMode = editMode;
    }

    // Create the two complication drawables and read the saved editor settings.
    function onLayout(dc as Dc) as Void {
        var cx = dc.getWidth() / 2;
        var cy = dc.getHeight() / 2;
        // two slots: "top" above the time, "bottom" below it
        _topDrawable = new ComplicationDrawable({
            :identifier => "TopComplication", :centerX => cx, :centerY => cy - 88,
            :color => DEFAULT_DATA_COL });
        _bottomDrawable = new ComplicationDrawable({
            :identifier => "BottomComplication", :centerX => cx, :centerY => cy + 84,
            :color => DEFAULT_DATA_COL });

        var settings = WatchFaceConfig.getSettings(null);
        // null only on watches that do not support the native editor
        if (settings != null) {
            updateConfiguration(settings, null);
        } else {
            updateComplicationText(_topDrawable, _topId);
            updateComplicationText(_bottomDrawable, _bottomId);
        }

        // Live updates only on the real watch face; the editor just needs a snapshot.
        if (!_editMode) {
            Complications.subscribeToUpdates(_topId);
            Complications.subscribeToUpdates(_bottomId);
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
                var c = list[i];
                var slot = c.uniqueIdentifier;
                var cid = c.complicationId;
                if (slot == null) {
                    continue;
                }
                if (slot == ComplicationLocation.TOP) {
                    if (cid == null) { cid = new Complications.Id(DEFAULT_TOP_TYPE); }
                    updateComplicationText(_topDrawable, cid);
                    if (_topId.getType() != cid.getType()) { _topId = cid; }
                } else if (slot == ComplicationLocation.BOTTOM) {
                    if (cid == null) { cid = new Complications.Id(DEFAULT_BOTTOM_TYPE); }
                    updateComplicationText(_bottomDrawable, cid);
                    if (_bottomId.getType() != cid.getType()) { _bottomId = cid; }
                }
            }
        }

        _editingComplication = (editedType == WatchUi.WATCH_FACE_CONFIG_TYPE_COMPLICATION);
        WatchUi.requestUpdate();
    }

    // Complication value changed on the watch (e.g. steps went up).
    function onComplicationChange(id as Complications.Id) as Void {
        if (id.equals(_topId)) {
            updateComplicationText(_topDrawable, id);
        } else if (id.equals(_bottomId)) {
            updateComplicationText(_bottomDrawable, id);
        }
        WatchUi.requestUpdate();
    }

    function updateComplicationText(drawable as ComplicationDrawable?, id as Complications.Id) as Void {
        if (drawable == null) {
            return;
        }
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
    function getTappedComplication(x as Number, y as Number) as ComplicationLocation.Value? {
        if (_topDrawable != null && (_topDrawable as ComplicationDrawable).containsPoint(x, y)) {
            return ComplicationLocation.TOP;
        }
        if (_bottomDrawable != null && (_bottomDrawable as ComplicationDrawable).containsPoint(x, y)) {
            return ComplicationLocation.BOTTOM;
        }
        return null;
    }

    // The system asks for the drawable of the complication the user selected in the editor.
    function getComplication(complication as ComplicationRef) as ComplicationDrawableRef or Null {
        var drawable = null;
        _editingComplication = true;
        if (complication.uniqueIdentifier == ComplicationLocation.TOP) {
            drawable = _topDrawable;
            _selectedId = _topId;
        } else if (complication.uniqueIdentifier == ComplicationLocation.BOTTOM) {
            drawable = _bottomDrawable;
            _selectedId = _bottomId;
        }
        WatchUi.requestUpdate();
        if (drawable == null) {
            return null;
        }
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

    // Draw both complications; the one being edited is hidden so the editor can pulse it.
    private function drawComplications(dc as Dc) as Void {
        var top = _topDrawable as ComplicationDrawable;
        var bottom = _bottomDrawable as ComplicationDrawable;
        top.setColor(_complicationColor);
        bottom.setColor(_complicationColor);

        top.setVisible(!(_editingComplication && _selectedId != null && _selectedId.equals(_topId)));
        bottom.setVisible(!(_editingComplication && _selectedId != null && _selectedId.equals(_bottomId)));
        top.draw(dc);
        bottom.draw(dc);

        // Visible again, so the editor can ask for them
        top.setVisible(true);
        bottom.setVisible(true);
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

        // Hour ticks (longer every 6 hours) and labels 0 / 6 / 12 / 18
        dc.setPenWidth(2);
        dc.setColor(COL_TICK, Graphics.COLOR_TRANSPARENT);
        for (var i = 0; i < 24; i++) {
            var deg = clockDeg(i);
            var len = (i % 6 == 0) ? 22 : 12;
            var p1 = pointAt(cx, cy, R - 12, deg);
            var p2 = pointAt(cx, cy, R - 12 - len, deg);
            dc.drawLine(p1[0], p1[1], p2[0], p2[1]);
        }
        dc.setColor(COL_TEXT, Graphics.COLOR_TRANSPARENT);
        var labels = (_style == Styles.PLAIN) ? [] : [ 0, 6, 12, 18 ];
        for (var j = 0; j < labels.size(); j++) {
            var lp = pointAt(cx, cy, R - 50, clockDeg(labels[j]));
            dc.drawText(lp[0], lp[1], Graphics.FONT_XTINY, labels[j].toString(),
                        Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
        }

        // Markers on the ring: sunrise/sunset (big), dawn/dusk (small)
        if (!_lowPower) {
            var sp = pointAt(cx, cy, R, clockDeg(_sunriseH));
            var ep = pointAt(cx, cy, R, clockDeg(_sunsetH));
            dc.setColor(COL_DAY, Graphics.COLOR_TRANSPARENT);
            dc.fillCircle(sp[0], sp[1], 8);
            dc.fillCircle(ep[0], ep[1], 8);
            if (_dawn1H != null && _dusk1H != null) {
                var dp = pointAt(cx, cy, R, clockDeg(_dawn1H));
                var up = pointAt(cx, cy, R, clockDeg(_dusk1H));
                dc.setColor(COL_CIVIL, Graphics.COLOR_TRANSPARENT);
                dc.fillCircle(dp[0], dp[1], 6);
                dc.fillCircle(up[0], up[1], 6);
            }
        }

        // Current time: hand + marker on the ring
        var clock = System.getClockTime();
        var nowH = clock.hour + clock.min / 60.0;
        var nowDeg = clockDeg(nowH);
        var h1 = pointAt(cx, cy, 24, nowDeg);
        var h2 = pointAt(cx, cy, R - 6, nowDeg);
        dc.setColor(COL_TEXT, Graphics.COLOR_TRANSPARENT);
        dc.setPenWidth(_lowPower ? 2 : 4);
        dc.drawLine(h1[0], h1[1], h2[0], h2[1]);
        if (!_lowPower) {
            dc.fillCircle(h2[0], h2[1], 10);
            dc.setColor(_accentColor, Graphics.COLOR_TRANSPARENT);
            dc.fillCircle(h2[0], h2[1], 5);
        }

        // Digital time in the middle (24h) + date
        var timeStr = clock.hour.format("%02d") + ":" + clock.min.format("%02d");
        dc.setColor(COL_TEXT, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, cy + 8, _lowPower ? Graphics.FONT_MEDIUM : Graphics.FONT_NUMBER_MILD, timeStr,
                    Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

        if (!_lowPower) {
            drawComplications(dc);
        }
    }
}
