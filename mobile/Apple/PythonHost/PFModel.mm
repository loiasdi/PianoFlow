#include <TargetConditionals.h>
#if TARGET_OS_IOS
#include <Python/Python.h>
#else
#include <Python.h>
#endif
#import <Foundation/Foundation.h>
#include <onnxruntime/onnxruntime_cxx_api.h>
#include <array>

// Only used by PFTranscribe while it owns the interpreter on PythonWorker.
// Drop the native session even when Python keeps a traceback or a callback.
namespace {
Ort::Session *active = nullptr;
BOOL (^advance)(double) = nil;
constexpr const char *names[] = {"reg_onset_output", "reg_offset_output", "frame_output",
    "velocity_output", "reg_pedal_onset_output", "reg_pedal_offset_output", "pedal_frame_output"};

PyObject *window(PyObject *, PyObject *args) {
    PyObject *audio = nullptr;
    double progress;
    if (!PyArg_ParseTuple(args, "Od", &audio, &progress)) return nullptr;
    if (!active || !advance || !advance(progress))
        return PyErr_Format(PyExc_InterruptedError, "cancelled");
    Py_buffer view;
    if (PyObject_GetBuffer(audio, &view, PyBUF_C_CONTIGUOUS | PyBUF_FORMAT | PyBUF_WRITABLE))
        return nullptr;
    PyObject *bytes = nullptr;
    try {
        if (view.ndim != 1 || view.len != 160000 * sizeof(float) || strcmp(view.format, "f"))
            throw std::runtime_error("invalid PCM");
        const int64_t shape[] = {1, 160000};
        auto mem = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
        auto x = Ort::Value::CreateTensor<float>(mem, (float *)view.buf, 160000, shape, 2);
        const char *input = "audio";
        auto outputs = active->Run(Ort::RunOptions{nullptr}, &input, &x, 1, names, 7);
        for (size_t i = 0; i < 7; i++) {
            auto spec = outputs.at(i).GetTensorTypeAndShapeInfo();
            const std::vector<int64_t> expected{1, 1001, i < 4 ? 88 : 1};
            if (spec.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT || spec.GetShape() != expected)
                throw std::runtime_error("invalid tensor");
        }
        bytes = PyBytes_FromStringAndSize(nullptr, 1001 * (4 * 88 + 3) * sizeof(float));
        if (bytes) {
            char *dest = PyBytes_AS_STRING(bytes);
            for (size_t i = 0; i < 7; ++i) {
                auto n = 1001 * (i < 4 ? 88 : 1) * sizeof(float);
                memcpy(dest, outputs[i].GetTensorData<float>(), n);
                dest += n;
            }
        }
    } catch (const std::exception &) {
        Py_CLEAR(bytes);
        PyErr_SetString(PyExc_ValueError, "钢琴识别失败，请检查模型或尝试更短的视频。");
    }
    PyBuffer_Release(&view);
    return bytes;
}
PyMethodDef method = {"run_window", window, METH_VARARGS, nullptr};
}

extern "C" PyObject *PFRecognize(NSString *model, NSString *pcm, NSString *output, double peak,
                                BOOL (^progress)(double)) {
    PyObject *result = nullptr;
    try {
        // Share only the process environment. The model and its buffers
        // still belong to this import and are released on every exit.
        static const Ort::Env env = [] {
            Ort::Env runtime(ORT_LOGGING_LEVEL_ERROR, "PianoFlow");
            runtime.DisableTelemetryEvents();
            return runtime;
        }();
        Ort::SessionOptions options;
        options.DisableCpuMemArena();
        options.DisableMemPattern();
        options.SetIntraOpNumThreads(2);
        options.SetInterOpNumThreads(1);
        options.AddConfigEntry("session.intra_op.allow_spinning", "0");
        options.SetGraphOptimizationLevel(GraphOptimizationLevel::ORT_ENABLE_BASIC);
        Ort::Session session(env, model.fileSystemRepresentation, options);
        if (session.GetInputCount() != 1 || session.GetOutputCount() != 7)
            throw std::runtime_error("unexpected model");
        active = &session;
        advance = progress;
        PyObject *module = PyImport_ImportModule("pf_mobile.recognize");
        PyObject *fn = module ? PyCFunction_New(&method, nullptr) : nullptr;
        if (fn) result = PyObject_CallMethod(module, "recognize", "ssdO",
                                             pcm.UTF8String, output.UTF8String, peak, fn);
        Py_XDECREF(fn);
        Py_XDECREF(module);
    } catch (const std::exception &) {
        PyErr_SetString(PyExc_ValueError, "无法载入离线钢琴识别模型。");
    }
    advance = nil;
    active = nullptr;
    return result;
}
