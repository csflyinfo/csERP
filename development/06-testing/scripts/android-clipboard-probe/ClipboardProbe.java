import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Context;
import android.os.IBinder;
import java.lang.reflect.InvocationTargetException;
import java.lang.reflect.Method;

/** 隔离测试用原生剪贴板探针；不参与 APP 或后端构建。 */
public final class ClipboardProbe {
  private static Object call(Object target, String name, Class<?>[] types, Object... args)
      throws Exception {
    try {
      Method method = target.getClass().getMethod(name, types);
      method.setAccessible(true);
      return method.invoke(target, args);
    } catch (InvocationTargetException error) {
      Throwable cause = error.getCause();
      System.out.println(name + "Error=" + cause);
      cause.printStackTrace(System.out);
      return null;
    }
  }

  public static void main(String[] args) throws Exception {
    String packageName = "com.erp.sales.sales_app";
    for (String arg : args) {
      if (arg.startsWith("package=")) packageName = arg.substring("package=".length());
    }
    Class<?> serviceManager = Class.forName("android.os.ServiceManager");
    IBinder binder = (IBinder) serviceManager.getMethod("getService", String.class)
        .invoke(null, Context.CLIPBOARD_SERVICE);
    Class<?> stub = Class.forName("android.content.IClipboard$Stub");
    Object clipboard = stub.getMethod("asInterface", IBinder.class).invoke(null, binder);
    if (args.length == 2 && "set".equals(args[0])) {
      call(clipboard, "setPrimaryClip",
          new Class<?>[] {ClipData.class, String.class},
          ClipData.newPlainText("sales-app-native-probe", args[1]), packageName);
    }
    Object hasClip = call(clipboard, "hasPrimaryClip",
        new Class<?>[] {String.class}, packageName);
    System.out.println("hasPrimaryClip=" + hasClip);
    ClipData clip = (ClipData) call(clipboard, "getPrimaryClip",
        new Class<?>[] {String.class}, packageName);
    if (clip == null) {
      System.out.println("clip=null");
      return;
    }
    System.out.println("itemCount=" + clip.getItemCount());
    for (int i = 0; i < clip.getItemCount(); i++) {
      CharSequence text = clip.getItemAt(i).getText();
      System.out.println("text[" + i + "]=" + text);
    }
  }
}
