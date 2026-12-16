import Toybox.Complications;
import Toybox.Graphics;
import Toybox.Lang;
import Toybox.Math;
import Toybox.Weather;
import Toybox.WatchUi;
import Toybox.System;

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

    // options: :identifier, :centerX, :centerY, :color
    function initialize(options as Dictionary) {
        var cx = options[:centerX] as Number;
        var cy = options[:centerY] as Number;
        Drawable.initialize({
            :identifier => options[:identifier],
            :locX => cx - BOX_W / 2,
            :locY => cy - BOX_H / 2,
            :width => BOX_W,
            :height => BOX_H
        });
        var c = options[:color] as Graphics.ColorType?;
        if (c != null) {
            _color = c;
        }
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
        var iconY = (locY + 18).toNumber();
        var textY = (locY + 42).toNumber();
        if (_value.length() == 0) {
            iconY = (locY + height / 2).toNumber();   // icon only (weather): centre it
        }

        var col = _color;
        var isBattery = (_type == Complications.COMPLICATION_TYPE_BATTERY);
        if (isBattery && _number != null && _number < 15) {
            col = 0xFF4040;
        }
        dc.setColor(col, Graphics.COLOR_TRANSPARENT);
        dc.setPenWidth(2);

        if (isBattery) {
            drawBattery(dc, cx, iconY);
        } else {
            var icon = iconFor();
            if (icon != null) {
                var x0 = cx - icon.getWidth() / 2;
                var y0 = iconY - icon.getHeight() / 2;
                if (dc has :drawBitmap2) {
                    dc.drawBitmap2(x0, y0, icon, { :tintColor => col });
                } else {
                    dc.drawBitmap(x0, y0, icon);
                }
            } else {
                // No icon for this data type (e.g. date): just the value, centred, no label
                if (_value.length() > 0) {
                    dc.drawText(cx, (locY + height / 2).toNumber(), Graphics.FONT_XTINY, _value,
                                Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
                }
                return;
            }
        }
        if (_value.length() > 0) {
            dc.setColor(col, Graphics.COLOR_TRANSPARENT);
            dc.drawText(cx, textY, Graphics.FONT_XTINY, _value,
                        Graphics.TEXT_JUSTIFY_CENTER | Graphics.TEXT_JUSTIFY_VCENTER);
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
