// 应用主 Ability：读取启动参数里的 host/token（来自 aa start --ps），存进 AppStorage 供页面自动连接。
import UIAbility from '@ohos.app.ability.UIAbility';
import window from '@ohos.window';
import display from '@ohos.display';
import AbilityConstant from '@ohos.app.ability.AbilityConstant';
import Want from '@ohos.app.ability.Want';
import hilog from '@ohos.hilog';

export default class EntryAbility extends UIAbility {
  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    const params = want.parameters as Record<string, string>;
    if (params) {
      if (params.host) AppStorage.setOrCreate('cfgHost', params.host);
      if (params.token) AppStorage.setOrCreate('cfgToken', params.token);
      if (params.term) AppStorage.setOrCreate('cfgTerm', params.term);
    }
    hilog.info(0x0000, 'HerdrPhone', 'onCreate host=%{public}s', (params && params.host) || '');
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    windowStage.loadContent('pages/Index', (err) => {
      if (err.code) {
        hilog.error(0x0000, 'HerdrPhone', 'loadContent failed: %{public}s', JSON.stringify(err));
      }
    });
    // 全屏沉浸：内容铺到状态栏/导航条下面，状态栏改深色，不浪费上下空间
    try {
      const win = windowStage.getMainWindowSync();
      win.setWindowLayoutFullScreen(true);
      win.setWindowSystemBarProperties({
        statusBarColor: '#21252b',
        statusBarContentColor: '#ffffff',
        navigationBarColor: '#21252b',
        navigationBarContentColor: '#ffffff',
      });
      const d = display.getDefaultDisplaySync().densityPixels;
      const top = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM).topRect.height;
      const bottom = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR).bottomRect.height;
      AppStorage.setOrCreate('safeTop', Math.round(top / d));
      AppStorage.setOrCreate('safeBottom', Math.round(bottom / d));
    } catch (e) {
      hilog.error(0x0000, 'HerdrPhone', 'fullscreen setup failed: %{public}s', JSON.stringify(e));
    }
  }

  onDestroy(): void {
    hilog.info(0x0000, 'HerdrPhone', 'onDestroy');
  }
}
