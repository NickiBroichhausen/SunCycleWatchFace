import Toybox.Application;
import Toybox.Lang;
import Toybox.WatchUi;

// App entry point. Keep the class name in sync with manifest.xml
// (entry="SunCycleWatchFaceApp").
class SunCycleWatchFaceApp extends Application.AppBase {

    // true when the watch face was started by the on-device watch face editor
    private var _editMode as Boolean = false;

    function initialize() {
        AppBase.initialize();
    }

    function onStart(state as Dictionary?) as Void {
        if (state != null) {
            var active = state[:launchedFromWatchFaceSettingsEditor] as Boolean?;
            if (active == true) {
                _editMode = true;
            }
        }
    }

    function getInitialView() as [Views] or [Views, InputDelegates] {
        var view = new SunCycleWatchFaceView(_editMode);
        if (_editMode) {
            return [ view, new SunCycleWatchFaceDelegate(view) ];
        }
        return [ view ];
    }
}
