pragma Singleton
import QtQuick
import Quickshell.Io
QtObject {
 id:motion
 property string mode:"subtle"
 readonly property bool enabled:mode!=="off"
 readonly property int quick:mode==="off"?0:mode==="reduced"?60:100
 readonly property int reveal:mode==="off"?0:mode==="reduced"?80:140
 property FileView preference:FileView {
  path:"/home/xhr1s/.config/xhr1s-desktop/motion-mode";watchChanges:true;printErrors:false
  onFileChanged:reload()
  onLoaded:{const value=text().trim();if(["subtle","reduced","off"].includes(value))motion.mode=value;}
 }
}
