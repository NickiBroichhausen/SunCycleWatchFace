import Toybox.Complications;
import Toybox.Graphics;
import Toybox.Lang;
import Toybox.Math;
import Toybox.Weather;
import Toybox.WatchUi;
import Toybox.System;
import Toybox.Time;
import Toybox.Time.Gregorian;

// One complication slot: a small icon (bitmap from resources/drawables/icons) with the value underneath.
// The drawable occupies a box of 110 x 64 px around (centerX, centerY). The watch face
// editor uses that box as the tap / highlight area.
class ComplicationDrawable extends WatchUi.Drawable {

    private const BOX_W = 110;
    private const BOX_H = 64;

    private var _color as Graphics.ColorType = Graphics.COLOR_WHITE;
    private var _type as Number = 0;
    private var _label as String = "";
    private var _value as String = "";
    private var _number as Number? = null;   // battery percent, or the weather condition
    private var _iconCache as Dictionary = {};
    private const WEEK_FONT_PX  = 22;      // letter size of the week bar
    private const WEEK_SPACING_PX = 20;    // distance between two days along the arc
    private const WEEK_PILL_R   = 12;      // radius of today's circle
    private var _showHint as Boolean = false;   // editor only: show "+" on an empty slot
    private var _dialX as Number = 208;
    private var _dialY as Number = 208;
    private var _weekFont = null;
    private var _weekFontReady as Boolean = false;
    private var _weekFontToday = null;

    // options: :identifier, :centerX, :centerY, :color, :dialX, :dialY (dial centre), optional :boxW, :boxH
    function initialize(options as Dictionary) {
        var cx = options[:centerX] as Number;
        var cy = options[:centerY] as Number;
        var bw = BOX_W;
        var bh = BOX_H;
        if (options[:boxW] != null) { bw = options[:boxW] as Number; }
        if (options[:boxH] != null) { bh = options[:boxH] as Number; }
        if (options[:dialX] != null) { _dialX = options[:dialX] as Number; }
        if (options[:dialY] != null) { _dialY = options[:dialY] as Number; }
        Drawable.initialize({
            :identifier => options[:identifier],
            :locX => cx - bw / 2,
            :locY => cy - bh / 2,
            :width => bw,
            :height => bh
        });
        var c = options[:color] as Graphics.ColorType?;
        if (c != null) {
            _color = c;
        }
    }

    function setHint(on as Boolean) as Void {
        _showHint = on;
    }

    function clearContent() as Void {
        _type = 0;
        _label = "";
        _value = "";
        _number = null;
    }

    function setColor(color as Graphics.ColorType) as Void {
        _color = color;
    }

    // type = Complications.COMPLICATION_TYPE_*; number = battery percent or weather condition
    function setContent(type as Number, label as String, value as String, number as Number?) as Void {
        _type = type;
        _label = label;
        _value = value;
        _number = number;
    }

    function getBoundingBox() as Graphics.BoundingBox {
        var boundingBox = new Graphics.BoundingBox();
        boundingBox.addRectangle(locX.toNumber(), locY.toNumber(), width.toNumber(), height.toNumber());
        return boundingBox;
    }

    function containsPoint(x as Number, y as Number) as Boolean {
        return getBoundingBox().includesPoint(x, y);
    }

    function draw(dc as Dc) as Void {
        try {
            drawInner(dc);
        } catch (ex) {
            System.println("complication draw error: " + ex.getErrorMessage());
        }
    }

    private function drawInner(dc as Dc) as Void {
        // The editor hides the slot it is currently highlighting
        if (!isVisible) {
            return;
        }
        var cx = (locX + width / 2).toNumber();

        // Any slot with the weekday + date data type draws the week bar instead of text
        if (_type == Complications.COMPLICATION_TYPE_WEEKDAY_MONTHDAY) {
            drawWeekBar(dc);
            return;
        }

        var midY = (locY + height / 2).toNumber();

        // Empty slot: nothing, except a faint "+" in the editor so the slot can be found
        if (_type == 0 && _value.length() == 0) {
            if (_showHint) {
                dc.setColor(0x505050, Graphics.COLOR_TRANSPARENT);
                dc.drawText(cx, midY, Graphics.FONT_XTINY, "+",
                            Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
            }
            return;
        }

        var col = _color;
        var isBattery = (_type == Complications.COMPLICATION_TYPE_BATTERY);
        if (isBattery && _number != null && _number < 15) {
            col = 0xFF4040;
        }
        dc.setColor(col, Graphics.COLOR_TRANSPARENT);
        dc.setPenWidth(2);

        // Icon and value in ONE line: [icon] value, the pair centred in the slot
        var icon = isBattery ? null : iconFor();
        if (!isBattery && icon == null) {
            // No icon for this data type (e.g. date): just the value, centred, no label
            if (_value.length() > 0) {
                dc.drawText(cx, midY, Graphics.FONT_XTINY, _value,
                            Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
            }
            return;
        }

        var iconW = isBattery ? 28 : icon.getWidth();   // battery: body 24 + tip 4
        var gap = 6;
        var tw = (_value.length() > 0) ? dc.getTextWidthInPixels(_value, Graphics.FONT_XTINY) : 0;
        var total = iconW + ((tw > 0) ? gap + tw : 0);
        var x0 = cx - total / 2;

        if (isBattery) {
            drawBattery(dc, x0 + 12, midY);
        } else {
            var y0 = midY - icon.getHeight() / 2;
            if (dc has :drawBitmap2) {
                dc.drawBitmap2(x0, y0, icon, { :tintColor => col });
            } else {
                dc.drawBitmap(x0, y0, icon);
            }
        }
        if (tw > 0) {
            dc.setColor(col, Graphics.COLOR_TRANSPARENT);
            dc.drawText(x0 + iconW + gap, midY, Graphics.FONT_XTINY, _value,
                        Graphics.TEXT_JUSTIFY_LEFT | Graphics.TEXT_JUSTIFY_VCENTER);
        }
    }

    // Which day of the week is it? Monday = 0 ... Sunday = 6.
    // First tries to read it from the complication text ("Tue 16", "Di 16"), because that is
    // what the watch shows; if the text is in another language, falls back to the watch clock.
    private function weekdayIndex() as Number {
        if (_value.length() >= 2) {
            var two = _value.substring(0, 2).toLower();
            var en = [ "mo", "tu", "we", "th", "fr", "sa", "su" ];
            var de = [ "mo", "di", "mi", "do", "fr", "sa", "so" ];
            for (var i = 0; i < 7; i++) {
                if (two.equals(en[i]) || two.equals(de[i])) {
                    return i;
                }
            }
        }
        var dow = Gregorian.info(Time.now(), Time.FORMAT_SHORT).day_of_week as Number;
        return (dow + 5) % 7;   // day_of_week: Sunday = 1 ... Saturday = 7
    }

    // Weekend colour: red, unless the data colour is itself reddish (then it would not stand out)
    private function weekendColor(base as Number) as Number {
        var dr = ((base >> 16) & 0xFF) - 0xFF;
        var dg = ((base >> 8) & 0xFF) - 0x40;
        var db = (base & 0xFF) - 0x40;
        if (dr * dr + dg * dg + db * db < 110 * 110) {
            return 0x8c9fff;   // light blue
        }
        return 0xff9f8c;       // light red
    }

    // Week bar: M T W T F S S on an arc around the dial centre, concentric with the rings.
    // Works in every slot: above the dial centre the letters curve like a frown, below it like a smile.
    // Today = filled circle in the data colour with a black letter; other days dimmed.
    private function drawWeekBar(dc as Dc) as Void {
        var today = weekdayIndex();
        var letters = [ "M", "T", "W", "T", "F", "S", "S" ];

        if (!_weekFontReady) {
            _weekFontReady = true;
            if (Graphics has :getVectorFont) {
                _weekFont = Graphics.getVectorFont({
                    :face => [ "RobotoCondensedBold", "RobotoBold", "BionicBold", "RobotoRegular" ],
                    :size => WEEK_FONT_PX });
                _weekFontToday = Graphics.getVectorFont({
                    :face => [ "RobotoCondensedBold", "RobotoBold", "BionicBold", "RobotoRegular" ],
                    :size => Math.round(WEEK_FONT_PX * 1.4).toNumber() });
            }
        }
        var font = (_weekFont != null) ? _weekFont : Graphics.FONT_XTINY;

        // arc radius from the slot position (+4 because the middle letter sits on the arc's outer point)
        var slotY = locY + height / 2.0;
        var above = (slotY < _dialY);
        var r = (above ? (_dialY - slotY) : (slotY - _dialY)) + 4;
        var step = WEEK_SPACING_PX / r * 180.0 / Math.PI;   // degrees between two days

        for (var i = 0; i < 7; i++) {
            // degrees clockwise from the top; Monday is always on the left
            var deg = above ? ((i - 3) * step) : (180.0 + (3 - i) * step);
            deg = Math.round(deg).toNumber();
            var rad = deg * Math.PI / 180.0;
            var lx = _dialX + r * Math.sin(rad);
            var ly = _dialY - r * Math.cos(rad);
            var isToday = (i == today);
            var isWeekend  = (i >= 5);   // Saturday, Sunday
            var base = isWeekend ? weekendColor(_color) : _color;
            var dim   = (base >> 1) & 0x7F7F7F;   // half-bright, for days that aren't today
            // if (isToday) {
            //     dc.setColor(base, Graphics.COLOR_TRANSPARENT);
            //     dc.fillCircle(lx, ly, WEEK_PILL_R);
            // }
            // dc.setColor(isToday ? Graphics.COLOR_BLACK : dim, Graphics.COLOR_TRANSPARENT);
            dc.setColor(isToday ? base : dim, Graphics.COLOR_TRANSPARENT);
            if (dc has :drawRadialText) {
                // Capitals are about as tall as ascent minus descent; the letter's middle is half of that
                // away from its baseline.
                var dayFont = (isToday && _weekFontToday != null) ? _weekFontToday : font;
                var half = (Graphics.getFontAscent(dayFont) - Graphics.getFontDescent(dayFont)) / 2.0;
                dc.drawRadialText(_dialX, _dialY, dayFont, letters[i], Graphics.TEXT_JUSTIFY_CENTER,
                                  90 - deg, above ? (r - half) : (r + half),
                                  above ? Graphics.RADIAL_TEXT_DIRECTION_CLOCKWISE
                                        : Graphics.RADIAL_TEXT_DIRECTION_COUNTER_CLOCKWISE);
            } else {
                dc.drawText(lx, ly, font, letters[i],
                            Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
            }
        }
    }

    // Battery outline, filled according to the charge
    private function drawBattery(dc as Dc, x as Number, y as Number) as Void {
        dc.drawRoundedRectangle(x - 12, y - 7, 24, 14, 3);
        dc.fillRectangle(x + 13, y - 3, 3, 6);
        var p = (_number != null) ? _number : 0;
        var fillW = (18 * p / 100).toNumber();
        if (fillW > 0) {
            dc.fillRectangle(x - 9, y - 4, fillW, 8);
        }
    }

    // Bitmap icon for the current data type (loaded once, then cached). null = no icon.
    private function iconFor() as WatchUi.BitmapResource? {
        var key = _type;
        if (_type == Complications.COMPLICATION_TYPE_CURRENT_WEATHER
            || _type == Complications.COMPLICATION_TYPE_FORECAST_WEATHER_1DAY
            || _type == Complications.COMPLICATION_TYPE_FORECAST_WEATHER_2DAY
            || _type == Complications.COMPLICATION_TYPE_FORECAST_WEATHER_3DAY) {
            key = 1000 + weatherGroup(_number);
        }
        var cached = _iconCache[key];
        if (cached != null) {
            return cached as WatchUi.BitmapResource;
        }

        var res = null;
        switch (key) {
            case Complications.COMPLICATION_TYPE_STEPS:              res = Rez.Drawables.IconSteps; break;
            case Complications.COMPLICATION_TYPE_HEART_RATE:         res = Rez.Drawables.IconHeart; break;
            case Complications.COMPLICATION_TYPE_CALORIES:           res = Rez.Drawables.IconCalories; break;
            case Complications.COMPLICATION_TYPE_FLOORS_CLIMBED:     res = Rez.Drawables.IconFloors; break;
            case Complications.COMPLICATION_TYPE_INTENSITY_MINUTES:  res = Rez.Drawables.IconIntensity; break;
            case Complications.COMPLICATION_TYPE_NOTIFICATION_COUNT: res = Rez.Drawables.IconBell; break;
            case Complications.COMPLICATION_TYPE_BODY_BATTERY:       res = Rez.Drawables.IconBodybattery; break;
            case Complications.COMPLICATION_TYPE_STRESS:             res = Rez.Drawables.IconStress; break;
            case Complications.COMPLICATION_TYPE_SUNRISE:            res = Rez.Drawables.IconSunrise; break;
            case Complications.COMPLICATION_TYPE_SUNSET:             res = Rez.Drawables.IconSunset; break;
            case Complications.COMPLICATION_TYPE_ALTITUDE:           res = Rez.Drawables.IconAltitude; break;
            case Complications.COMPLICATION_TYPE_CURRENT_TEMPERATURE: res = Rez.Drawables.IconTemp; break;
            case Complications.COMPLICATION_TYPE_PULSE_OX:           res = Rez.Drawables.IconSpo2; break;
            case Complications.COMPLICATION_TYPE_RESPIRATION_RATE:   res = Rez.Drawables.IconResp; break;
            case Complications.COMPLICATION_TYPE_SOLAR_INPUT:        res = Rez.Drawables.IconSolar; break;
            case 1000: res = Rez.Drawables.IconWSunny; break;
            case 1001: res = Rez.Drawables.IconWPartly; break;
            case 1002: res = Rez.Drawables.IconWCloudy; break;
            case 1003: res = Rez.Drawables.IconWRain; break;
            case 1004: res = Rez.Drawables.IconWSnow; break;
            case 1005: res = Rez.Drawables.IconWStorm; break;
            case 1006: res = Rez.Drawables.IconWFog; break;
            case 1007: res = Rez.Drawables.IconWWind; break;
        }
        if (res == null) {
            return null;
        }
        var bmp = WatchUi.loadResource(res) as WatchUi.BitmapResource;
        _iconCache[key] = bmp;
        return bmp;
    }

    // Groups the many Weather.CONDITION_* values into our 8 weather icons.
    // 0 sunny, 1 partly cloudy, 2 cloudy, 3 rain, 4 snow, 5 thunderstorm, 6 fog, 7 wind
    private function weatherGroup(cond as Number?) as Number {
        if (cond == null) {
            return 2;
        }
        if (cond == Weather.CONDITION_CLEAR || cond == Weather.CONDITION_FAIR) {
            return 0;
        }
        if (cond == Weather.CONDITION_PARTLY_CLOUDY || cond == Weather.CONDITION_PARTLY_CLEAR
            || cond == Weather.CONDITION_MOSTLY_CLEAR || cond == Weather.CONDITION_THIN_CLOUDS) {
            return 1;
        }
        if (cond == Weather.CONDITION_RAIN || cond == Weather.CONDITION_LIGHT_RAIN || cond == Weather.CONDITION_HEAVY_RAIN
            || cond == Weather.CONDITION_SHOWERS || cond == Weather.CONDITION_LIGHT_SHOWERS
            || cond == Weather.CONDITION_HEAVY_SHOWERS || cond == Weather.CONDITION_SCATTERED_SHOWERS
            || cond == Weather.CONDITION_CHANCE_OF_SHOWERS || cond == Weather.CONDITION_DRIZZLE
            || cond == Weather.CONDITION_CLOUDY_CHANCE_OF_RAIN || cond == Weather.CONDITION_FREEZING_RAIN) {
            return 3;
        }
        if (cond == Weather.CONDITION_SNOW || cond == Weather.CONDITION_LIGHT_SNOW || cond == Weather.CONDITION_HEAVY_SNOW
            || cond == Weather.CONDITION_CHANCE_OF_SNOW || cond == Weather.CONDITION_CLOUDY_CHANCE_OF_SNOW
            || cond == Weather.CONDITION_FLURRIES || cond == Weather.CONDITION_SLEET
            || cond == Weather.CONDITION_RAIN_SNOW || cond == Weather.CONDITION_LIGHT_RAIN_SNOW
            || cond == Weather.CONDITION_HEAVY_RAIN_SNOW || cond == Weather.CONDITION_WINTRY_MIX
            || cond == Weather.CONDITION_ICE || cond == Weather.CONDITION_HAIL) {
            return 4;
        }
        if (cond == Weather.CONDITION_THUNDERSTORMS || cond == Weather.CONDITION_SCATTERED_THUNDERSTORMS
            || cond == Weather.CONDITION_CHANCE_OF_THUNDERSTORMS) {
            return 5;
        }
        if (cond == Weather.CONDITION_FOG || cond == Weather.CONDITION_MIST
            || cond == Weather.CONDITION_HAZY || cond == Weather.CONDITION_HAZE
            || cond == Weather.CONDITION_SMOKE || cond == Weather.CONDITION_DUST) {
            return 6;
        }
        if (cond == Weather.CONDITION_WINDY || cond == Weather.CONDITION_SQUALL) {
            return 7;
        }
        return 2;   // cloudy / anything else
    }
}
