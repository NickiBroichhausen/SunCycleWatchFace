import Toybox.Application.WatchFaceConfig;
import Toybox.Lang;
import Toybox.WatchUi;

// Handles input while the on-device watch face editor is open.
class SunCycleWatchFaceDelegate extends WatchUi.WatchFaceDelegate {

    private var _view as SunCycleWatchFaceView;

    function initialize(view as SunCycleWatchFaceView) {
        WatchFaceDelegate.initialize();
        _view = view;
    }

    // Style / colour / complication was changed in the editor
    function onWatchFaceConfigEdited(options as {:configId as $.Toybox.Application.WatchFaceConfig.Id, :type as WatchFaceConfigType?, :committed as $.Toybox.Lang.Boolean}) as Void {
        var id = options[:configId] as WatchFaceConfig.Id?;
        var type = options[:type] as WatchFaceConfigType?;
        if (id != null) {
            var settings = WatchFaceConfig.getSettings(id);
            if (settings != null) {
                _view.updateConfiguration(settings, type);
            }
        }
    }

    // The system wants the drawable of the selected complication
    function getComplicationDrawable(complication as ComplicationRef) as Drawable or ComplicationDrawableRef or Null {
        return _view.getComplication(complication);
    }

    // Tapping a complication in the editor selects it
    function onTap(clickEvent as ClickEvent) as $.Toybox.Lang.Boolean {
        var coords = clickEvent.getCoordinates();
        var selected = _view.getTappedComplication(coords[0], coords[1]);
        if (selected != null) {
            setSelectedComplication(selected);
            return true;
        }
        return false;
    }
}
