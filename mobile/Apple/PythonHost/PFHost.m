#include <TargetConditionals.h>
#if TARGET_OS_IOS
#include <Python/Python.h>
#else
#include <Python.h>
#endif
#import "PFHost.h"

static PyThreadState *threadState;
static PyObject *planner, *sampler;
static NSThread *worker;

static BOOL fail(NSError **error, NSString *reason) {
    if (error) *error = [NSError errorWithDomain:@"PianoFlow.Python" code:1
         userInfo:@{NSLocalizedDescriptionKey:reason}];
    return NO;
}

static BOOL exception(NSError **error, NSString *fallback) {
    PyObject *type = NULL, *value = NULL, *trace = NULL;
    PyErr_Fetch(&type, &value, &trace);
    PyObject *text = value ? PyObject_Str(value) : NULL;
    const char *str = text ? PyUnicode_AsUTF8(text) : NULL;
    if (str && (type == PyExc_ValueError || type == PyExc_ModuleNotFoundError)) {
        fallback = [NSString stringWithUTF8String:str] ?: fallback;
    }
#if DEBUG
    if (str) NSLog(@"Python: %s", str);
#endif
    Py_XDECREF(text); Py_XDECREF(type); Py_XDECREF(value); Py_XDECREF(trace);
    PyErr_Clear();
    return fail(error, fallback);
}

BOOL PFStart(NSString *resources, NSError **error) {
    if (worker) return (worker == NSThread.currentThread && threadState && sampler && planner)
                       || fail(error, @"解释器不可用，请重新启动。");
    worker = NSThread.currentThread;
    PyPreConfig pre;
    PyPreConfig_InitIsolatedConfig(&pre);
    pre.utf8_mode = 1;
    PyStatus status = Py_PreInitialize(&pre);
    if (PyStatus_Exception(status)) return fail(error, @"Python 预初始化失败。");
    PyConfig config;
    PyConfig_InitIsolatedConfig(&config);
    config.write_bytecode = 0;
    config.buffered_stdio = 0;
    config.site_import = 0;
    config.install_signal_handlers = 0;
    NSString *home = [resources stringByAppendingPathComponent:@"python"];
    status = PyConfig_SetBytesString(&config, &config.home, home.fileSystemRepresentation);
    // AppleFrameworkLoader resolves .fwork paths relative to sys.executable.
    if (!PyStatus_Exception(status))
        status = PyConfig_SetBytesString(&config, &config.executable,
                                         NSBundle.mainBundle.executablePath.fileSystemRepresentation);
    NSString *stdlib = [home stringByAppendingFormat:@"/lib/python%d.%d", PY_MAJOR_VERSION, PY_MINOR_VERSION];
    config.module_search_paths_set = 1;
    for (NSString *path in @[stdlib, [stdlib stringByAppendingString:@"/lib-dynload"],
                             [stdlib stringByAppendingString:@"/site-packages"],
                             [resources stringByAppendingString:@"/app"]]) {
        if (PyStatus_Exception(status)) break;
        wchar_t *wide = Py_DecodeLocale(path.fileSystemRepresentation, NULL);
        if (!wide) { PyConfig_Clear(&config); return fail(error, @"无法读取运行环境路径。"); }
        status = PyWideStringList_Append(&config.module_search_paths, wide);
        PyMem_RawFree(wide);
    }
    if (!PyStatus_Exception(status)) status = Py_InitializeFromConfig(&config);
    PyConfig_Clear(&config);
    if (PyStatus_Exception(status)) return fail(error, @"无法加载内置 Python。");
    PyObject *module = PyImport_ImportModule("pf_mobile");
    if (module) {
        planner = PyObject_GetAttrString(module, "plan");
        sampler = PyObject_GetAttrString(module, "sample");
        Py_DECREF(module);
    }
    BOOL ok = (planner && sampler) || exception(error, @"无法加载演奏引擎。");
    threadState = PyEval_SaveThread();
    return ok;
}

NSData *PFPlan(NSString *path, int split, int fps, double start, int track, double length, NSError **error) {
    if (worker != NSThread.currentThread || !planner) {
        fail(error, @"解释器未启动。");
        return nil;
    }
    PyEval_RestoreThread(threadState);
    PyObject *result = PyObject_CallFunction(planner, "siidid", path.UTF8String, split, fps, start, track, length);
    NSData *data = nil;
    if (result && PyBytes_Check(result) && PyBytes_Size(result) <= 8388608)
        data = [NSData dataWithBytes:PyBytes_AsString(result) length:PyBytes_Size(result)];
    else exception(error, @"无法读取演奏方案，请检查 MIDI。");
    Py_XDECREF(result);
    threadState = PyEval_SaveThread();
    return data;
}

static BOOL copyArray(PyObject *obj, void *dest, size_t size, Py_ssize_t rows, Py_ssize_t cols) {
    Py_buffer view;
    if (PyObject_GetBuffer(obj, &view, PyBUF_C_CONTIGUOUS | PyBUF_FORMAT) < 0) return NO;
    BOOL ok = view.ndim == 2 && view.shape[0] == rows && view.shape[1] == cols &&
        view.itemsize == 4 && view.format && strcmp(view.format, "f") == 0 &&
        view.len == rows * cols * 4 && (size_t)view.len == size;
    if (ok) memcpy(dest, view.buf, size);
    PyBuffer_Release(&view);
    return ok;
}

BOOL PFFrame(int frame, int width, int height, int style, BOOL score, void *params, size_t paramsSize,
             void *mesh, size_t meshSize, NSError **error) {
    if (worker != NSThread.currentThread || !sampler) return fail(error, @"没有演奏引擎。");
    PyEval_RestoreThread(threadState);
    PyObject *pair = PyObject_CallFunction(sampler, "iiiii", frame, width, height, style, (int)score);
    BOOL ok = pair && PyTuple_Check(pair) && PyTuple_Size(pair) == 2 &&
        copyArray(PyTuple_GetItem(pair, 0), params, paramsSize, 2048, 4) &&
        copyArray(PyTuple_GetItem(pair, 1), mesh, meshSize, 40018, 8);
    if (!ok) exception(error, @"手部或帧数据不完整。");
    Py_XDECREF(pair);
    threadState = PyEval_SaveThread();
    return ok;
}

extern PyObject *PFRecognize(NSString *, NSString *, NSString *, double, BOOL (^)(double));

BOOL PFTranscribe(NSString *model, NSString *pcm, NSString *output, double peak,
                  BOOL (^progress)(double), NSError **error) {
    if (worker != NSThread.currentThread || !planner) return fail(error, @"解释器未启动。");
    PyEval_RestoreThread(threadState);
    PyObject *result = PFRecognize(model, pcm, output, peak, progress);
    BOOL ok = result != NULL || exception(error, @"无法识别视频，请换用清晰的钢琴独奏。");
    Py_XDECREF(result);
    threadState = PyEval_SaveThread();
    return ok;
}
