import Toybox.Application.Storage;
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

    private var _lowPower = false;
    private var _sunriseH = 6.0;    // local decimal hours
    private var _sunsetH  = 18.0;
    private var _dawn1H   = null;   // civil dawn   (null = does not happen today)
    private var _dusk1H   = null;   // civil dusk
    private var _dawn2H   = null;   // nautical dawn
    private var _dusk2H   = null;   // nautical dusk
    private var _sunKey   = -1;     // month*100+day for which the values were computed

    function initialize() {
        WatchFace.initialize();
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

    // How many hours before sunrise (or after sunset) the sun is at elevation 'elev'.
    // Uses the NOAA solar declination formula; the sunrise/sunset themselves come from the
    // Weather API and this delta is applied on top, so both stay consistent.
    private function twilightDelta(latDeg, n, elev) {
        var g = 2.0 * Math.PI / 365.0 * (n - 1);
        var decl = 0.006918
                 - 0.399912 * Math.cos(g)       + 0.070257 * Math.sin(g)
                 - 0.006758 * Math.cos(2.0 * g) + 0.000907 * Math.sin(2.0 * g)
                 - 0.002697 * Math.cos(3.0 * g) + 0.00148  * Math.sin(3.0 * g);
        var lat = latDeg * Math.PI / 180.0;
        var hSun = hourAngle(lat, decl, -0.833);
        var hTw  = hourAngle(lat, decl, elev);
        if (hSun == null || hTw == null) {
            return null;
        }
        return (hTw - hSun) / 15.0;   // 15 degrees of hour angle = 1 hour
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

    // Small coloured dot + time text, left aligned.
    private function drawEntry(dc, x, y, color, hour) {
        dc.setColor(color, Graphics.COLOR_TRANSPARENT);
        dc.fillCircle(x, y, 5);
        dc.setColor(COL_TEXT, Graphics.COLOR_TRANSPARENT);
        dc.drawText(x + 12, y, Graphics.FONT_XTINY, fmtHours(hour),
                    Graphics.TEXT_JUSTIFY_LEFT | Graphics.TEXT_JUSTIFY_VCENTER);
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
        var labels = [ 0, 6, 12, 18 ];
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
            dc.setColor(COL_DAY, Graphics.COLOR_TRANSPARENT);
            dc.fillCircle(h2[0], h2[1], 5);
        }

        // Digital time in the middle (24h) + date
        var timeStr = clock.hour.format("%02d") + ":" + clock.min.format("%02d");
        dc.setColor(COL_TEXT, Graphics.COLOR_TRANSPARENT);
        dc.drawText(cx, cy - 20, _lowPower ? Graphics.FONT_MEDIUM : Graphics.FONT_NUMBER_MEDIUM, timeStr,
                    Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

        if (!_lowPower) {
            var d = Gregorian.info(Time.now(), Time.FORMAT_MEDIUM);
            dc.setColor(COL_TICK, Graphics.COLOR_TRANSPARENT);
            dc.drawText(cx, cy + 20, Graphics.FONT_XTINY, d.day_of_week + " " + d.day,
                        Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);

            // Left column = morning (dawn, sunrise), right column = evening (sunset, dusk).
            // The dot colour matches the ring.
            var lx = cx - 72;
            var rx = cx + 12;
            var y1 = cy + 52;
            var y2 = cy + 76;
            if (_dawn1H != null) { drawEntry(dc, lx, y1, COL_CIVIL, _dawn1H); }
            drawEntry(dc, lx, y2, COL_DAY, _sunriseH);
            drawEntry(dc, rx, y1, COL_DAY, _sunsetH);
            if (_dusk1H != null) { drawEntry(dc, rx, y2, COL_CIVIL, _dusk1H); }
        }
    }
}
