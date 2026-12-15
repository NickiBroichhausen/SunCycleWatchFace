import Toybox.Application;
import Toybox.WatchUi;

// App entry point. Keep the class name in sync with manifest.xml
// (entry="SunCycleWatchFaceApp") - the project wizard sets this when you name the project "SunCycleWatchFace".
class SunCycleWatchFaceApp extends Application.AppBase {

    function initialize() {
        AppBase.initialize();
    }

    function getInitialView() {
        return [ new SunCycleWatchFaceView() ];
    }
}
