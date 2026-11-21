/*
 * nc_opencl_runtime.c — OpenCL GPU runtime for NoodleCore.
 *
 * Provides a thin C wrapper over the OpenCL API that NC programs can call
 * to offload compute to the GPU. Designed to be linked automatically when
 * @gpu functions are detected.
 *
 * Architecture:
 *   NC code calls: nc_gpu_matmul_f32(A, B, C, M, K, N)
 *      ↓
 *   Runtime: upload A,B → run OpenCL kernel → download C
 *      ↓
 *   GPU executes: C = A × B on Vega 56 (2.7 TFLOPS FP32)
 *
 * Copyright (c) 2026 Michael van Erp. All rights reserved.
 */

#ifdef __APPLE__
#include <OpenCL/opencl.h>
#else
#include <CL/opencl.h>
#endif
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <stddef.h>

/* ============================================================
 * OpenCL Context Management (lazy-init singleton)
 * ============================================================ */

typedef struct {
    cl_platform_id platform;
    cl_device_id device;
    cl_context context;
    cl_command_queue queue;
    cl_device_type device_type;
    char device_name[256];
    int initialized;
    int available;
} nc_gpu_ctx_t;

static nc_gpu_ctx_t g_gpu = {0};
cl_ulong g_gpu_last_kernel_ns = 0;

/* Initialize OpenCL — returns 0 on success, -1 on failure */
int nc_gpu_init(void) {
    if (g_gpu.initialized)
        return g_gpu.available ? 0 : -1;
    g_gpu.initialized = 1;

    cl_int err;

    /* Get first platform */
    cl_uint num_platforms = 0;
    err = clGetPlatformIDs(1, &g_gpu.platform, &num_platforms);
    if (err != CL_SUCCESS || num_platforms == 0) {
        return -1;
    }

    /* Get GPU device */
    cl_uint num_devices = 0;
    err = clGetDeviceIDs(g_gpu.platform, CL_DEVICE_TYPE_GPU, 1,
                         &g_gpu.device, &num_devices);
    if (err != CL_SUCCESS || num_devices == 0) {
        return -1;
    }

    /* Get device name */
    clGetDeviceInfo(g_gpu.device, CL_DEVICE_NAME, sizeof(g_gpu.device_name),
                    g_gpu.device_name, NULL);

    /* Create context */
    g_gpu.context = clCreateContext(NULL, 1, &g_gpu.device, NULL, NULL, &err);
    if (err != CL_SUCCESS || !g_gpu.context) {
        return -1;
    }

    /* Create command queue with profiling enable */
#if defined(CL_VERSION_2_0)
    /* OpenCL 2.0+: use properties array */
    cl_queue_properties qprops[] = {
        CL_QUEUE_PROPERTIES, CL_QUEUE_PROFILING_ENABLE, 0
    };
    g_gpu.queue = clCreateCommandQueueWithProperties(
        g_gpu.context, g_gpu.device, qprops, &err);
#else
    g_gpu.queue = clCreateCommandQueue(
        g_gpu.context, g_gpu.device, CL_QUEUE_PROFILING_ENABLE, &err);
#endif
    if (err != CL_SUCCESS || !g_gpu.queue) {
        clReleaseContext(g_gpu.context);
        return -1;
    }

    g_gpu.available = 1;
    return 0;
}

/* Check if GPU is available */
int nc_gpu_available(void) {
    return nc_gpu_init() == 0;
}

/* Get GPU name */
const char *nc_gpu_name(void) {
    if (nc_gpu_init() != 0) return "No GPU";
    return g_gpu.device_name;
}

/* ============================================================
 * Buffer management
 * ============================================================ */

cl_mem nc_gpu_alloc(size_t size, cl_mem_flags flags) {
    if (nc_gpu_init() != 0) return NULL;
    cl_int err;
    cl_mem buf = clCreateBuffer(g_gpu.context, flags, size, NULL, &err);
    return (err == CL_SUCCESS) ? buf : NULL;
}

void nc_gpu_free(cl_mem buf) {
    if (buf) clReleaseMemObject(buf);
}

int nc_gpu_upload(cl_mem dst, const void *src, size_t size) {
    if (!g_gpu.available) return -1;
    cl_int err = clEnqueueWriteBuffer(g_gpu.queue, dst, CL_TRUE,
                                       0, size, src, 0, NULL, NULL);
    return (err == CL_SUCCESS) ? 0 : -1;
}

int nc_gpu_download(cl_mem src, void *dst, size_t size) {
    if (!g_gpu.available) return -1;
    cl_int err = clEnqueueReadBuffer(g_gpu.queue, src, CL_TRUE,
                                      0, size, dst, 0, NULL, NULL);
    return (err == CL_SUCCESS) ? 0 : -1;
}

/* ============================================================
 * Kernel compilation from source string
 * ============================================================ */

cl_kernel nc_gpu_build_kernel(const char *source, const char *kernel_name) {
    if (nc_gpu_init() != 0) return NULL;
    cl_int err;

    const char *sources[] = { source };
    cl_program program = clCreateProgramWithSource(
        g_gpu.context, 1, sources, NULL, &err);
    if (err != CL_SUCCESS) return NULL;

    err = clBuildProgram(program, 1, &g_gpu.device, NULL, NULL, NULL);
    if (err != CL_SUCCESS) {
        /* Get build log */
        size_t log_size = 0;
        clGetProgramBuildInfo(program, g_gpu.device, CL_PROGRAM_BUILD_LOG,
                               0, NULL, &log_size);
        if (log_size > 0) {
            char *log = (char *)malloc(log_size + 1);
            clGetProgramBuildInfo(program, g_gpu.device, CL_PROGRAM_BUILD_LOG,
                                   log_size, log, NULL);
            log[log_size] = '\0';
            fprintf(stderr, "[NC GPU] OpenCL build error:\n%s\n", log);
            free(log);
        }
        clReleaseProgram(program);
        return NULL;
    }

    cl_kernel kernel = clCreateKernel(program, kernel_name, &err);
    clReleaseProgram(program);  /* kernel holds a reference */
    return (err == CL_SUCCESS) ? kernel : NULL;
}

/* ============================================================
 * Matmul kernel: C[M,N] = A[M,K] * B[K,N]
 * ============================================================
 *
 * Uses tiled (blocked) algorithm with shared local memory.
 * Each work-group computes a TILE×TILE block of C.
 */

static const char *NC_GPU_MATMUL_SOURCE =
"__kernel void nc_matmul_gpu(\n"
"    __global const float *A,\n"
"    __global const float *B,\n"
"    __global float *C,\n"
"    const int M,\n"
"    const int K,\n"
"    const int N)\n"
"{\n"
"    /* TILE_SIZE determines work-group dimensions */\n"
"    const int TILE = 16;\n"
"    const int row = get_global_id(0);\n"
"    const int col = get_global_id(1);\n"
"    const int tx = get_local_id(0);\n"
"    const int ty = get_local_id(1);\n"
"\n"
"    __local float Asub[16][16];\n"
"    __local float Bsub[16][16];\n"
"\n"
"    float sum = 0.0f;\n"
"\n"
"    /* Loop over tiles of the K dimension */\n"
"    for (int kk = 0; kk < K; kk += TILE) {\n"
"        /* Load tiles into local memory */\n"
"        if (row < M && (kk + tx) < K)\n"
"            Asub[ty][tx] = A[row * K + kk + tx];\n"
"        else\n"
"            Asub[ty][tx] = 0.0f;\n"
"\n"
"        if (col < N && (kk + ty) < K)\n"
"            Bsub[ty][tx] = B[(kk + ty) * N + col];\n"
"        else\n"
"            Bsub[ty][tx] = 0.0f;\n"
"\n"
"        barrier(CLK_LOCAL_MEM_FENCE);\n"
"\n"
"        /* Compute partial dot product for this tile */\n"
"        for (int k = 0; k < TILE; k++) {\n"
"            sum += Asub[ty][k] * Bsub[k][tx];\n"
"        }\n"
"\n"
"        barrier(CLK_LOCAL_MEM_FENCE);\n"
"    }\n"
"\n"
"    if (row < M && col < N)\n"
"        C[row * N + col] = sum;\n"
"}\n";

static cl_kernel g_matmul_kernel = NULL;

static cl_kernel nc_get_matmul_kernel(void) {
    if (g_matmul_kernel) return g_matmul_kernel;
    g_matmul_kernel = nc_gpu_build_kernel(NC_GPU_MATMUL_SOURCE, "nc_matmul_gpu");
    return g_matmul_kernel;
}

/*
 * nc_gpu_matmul_f32 — GPU-accelerated matrix multiply.
 *
 * Uploads A and B to GPU, runs tiled matmul kernel, downloads C.
 * Falls back to CPU dispatch if GPU is unavailable.
 */

/* Forward declaration from nc_cpu_dispatch.c */
extern void nc_matmul_f32(const float *restrict, const float *restrict,
                          float *restrict, int, int, int);

void nc_gpu_matmul_f32(
    const float *A, const float *B, float *C,
    int M, int K, int N
) {
    /* Check GPU availability */
    if (nc_gpu_init() != 0) {
        /* Fallback to CPU */
        nc_matmul_f32(A, B, C, M, K, N);
        return;
    }

    cl_kernel kernel = nc_get_matmul_kernel();
    if (!kernel) {
        nc_matmul_f32(A, B, C, M, K, N);
        return;
    }

    size_t bytes_A = (size_t)M * K * sizeof(float);
    size_t bytes_B = (size_t)K * N * sizeof(float);
    size_t bytes_C = (size_t)M * N * sizeof(float);

    /* Create buffers (read-only for A,B; write-only for C) */
    cl_mem buf_A = nc_gpu_alloc(bytes_A, CL_MEM_READ_ONLY | CL_MEM_COPY_HOST_PTR);
    cl_mem buf_B = nc_gpu_alloc(bytes_B, CL_MEM_READ_ONLY | CL_MEM_COPY_HOST_PTR);
    cl_mem buf_C = nc_gpu_alloc(bytes_C, CL_MEM_WRITE_ONLY);

    if (!buf_A || !buf_B || !buf_C) {
        if (buf_A) nc_gpu_free(buf_A);
        if (buf_B) nc_gpu_free(buf_B);
        if (buf_C) nc_gpu_free(buf_C);
        nc_matmul_f32(A, B, C, M, K, N);
        return;
    }

    /* Upload data — CL_MEM_COPY_HOST_PTR copies during buffer creation,
     * but we still need explicit writes for correctness with existing pointers */
    nc_gpu_upload(buf_A, A, bytes_A);
    nc_gpu_upload(buf_B, B, bytes_B);

    /* Set kernel arguments */
    clSetKernelArg(kernel, 0, sizeof(cl_mem), &buf_A);
    clSetKernelArg(kernel, 1, sizeof(cl_mem), &buf_B);
    clSetKernelArg(kernel, 2, sizeof(cl_mem), &buf_C);
    clSetKernelArg(kernel, 3, sizeof(int), &M);
    clSetKernelArg(kernel, 4, sizeof(int), &K);
    clSetKernelArg(kernel, 5, sizeof(int), &N);

    /* Execute kernel with TILE=16 work-group dimensions */
    size_t local[2]  = {16, 16};
    /* Round up to nearest multiple of TILE */
    size_t global[2];
    global[0] = ((M + 15) / 16) * 16;
    global[1] = ((N + 15) / 16) * 16;

    cl_event event;
    cl_int err = clEnqueueNDRangeKernel(g_gpu.queue, kernel, 2,
                                         NULL, global, local, 0, NULL, &event);
    if (err == CL_SUCCESS) {
        clWaitForEvents(1, &event);

        /* Get profiling info for GPU timing */
        cl_ulong t_start = 0, t_end = 0;
        clGetEventProfilingInfo(event, CL_PROFILING_COMMAND_START,
                                 sizeof(cl_ulong), &t_start, NULL);
        clGetEventProfilingInfo(event, CL_PROFILING_COMMAND_END,
                                 sizeof(cl_ulong), &t_end, NULL);
        g_gpu_last_kernel_ns = t_end - t_start;

        clReleaseEvent(event);
    }

    /* Download result */
    nc_gpu_download(buf_C, C, bytes_C);

    /* Cleanup */
    nc_gpu_free(buf_A);
    nc_gpu_free(buf_B);
    nc_gpu_free(buf_C);
}

/* GPU timing (nanoseconds, last kernel execution) */

cl_ulong nc_gpu_last_kernel_time_ns(void) {
    return g_gpu_last_kernel_ns;
}


/* ============================================================
 * GEMV kernel: y[M] = A[M,K] * x[K]  (LLM inference pattern)
 * ============================================================ */

static const char *NC_GPU_GEMV_SOURCE =
"__kernel void nc_gemv_gpu(\n"
"    __global const float *A,\n"
"    __global const float *x,\n"
"    __global float *y,\n"
"    const int M,\n"
"    const int K)\n"
"{\n"
"    const int row = get_global_id(0);\n"
"    if (row >= M) return;\n"
"\n"
"    float sum = 0.0f;\n"
"    __global const float *a_row = A + (size_t)row * K;\n"
"    for (int k = 0; k < K; k++) {\n"
"        sum += a_row[k] * x[k];\n"
"    }\n"
"    y[row] = sum;\n"
"}\n";

static cl_kernel g_gemv_kernel = NULL;

static cl_kernel nc_get_gemv_kernel(void) {
    if (g_gemv_kernel) return g_gemv_kernel;
    g_gemv_kernel = nc_gpu_build_kernel(NC_GPU_GEMV_SOURCE, "nc_gemv_gpu");
    return g_gemv_kernel;
}

void nc_gpu_matvec_f32(
    const float *A, const float *x, float *y,
    int M, int K
) {
    if (nc_gpu_init() != 0) {
        /* Fallback to CPU */
        extern void nc_matvec_f32(const float *, const float *, float *, int, int);
        nc_matvec_f32(A, x, y, M, K);
        return;
    }

    cl_kernel kernel = nc_get_gemv_kernel();
    if (!kernel) {
        extern void nc_matvec_f32(const float *, const float *, float *, int, int);
        nc_matvec_f32(A, x, y, M, K);
        return;
    }

    size_t bytes_A = (size_t)M * K * sizeof(float);
    size_t bytes_x = (size_t)K * sizeof(float);
    size_t bytes_y = (size_t)M * sizeof(float);

    cl_mem buf_A = nc_gpu_alloc(bytes_A, CL_MEM_READ_ONLY);
    cl_mem buf_x = nc_gpu_alloc(bytes_x, CL_MEM_READ_ONLY);
    cl_mem buf_y = nc_gpu_alloc(bytes_y, CL_MEM_WRITE_ONLY);

    if (!buf_A || !buf_x || !buf_y) {
        if (buf_A) nc_gpu_free(buf_A);
        if (buf_x) nc_gpu_free(buf_x);
        if (buf_y) nc_gpu_free(buf_y);
        extern void nc_matvec_f32(const float *, const float *, float *, int, int);
        nc_matvec_f32(A, x, y, M, K);
        return;
    }

    nc_gpu_upload(buf_A, A, bytes_A);
    nc_gpu_upload(buf_x, x, bytes_x);

    clSetKernelArg(kernel, 0, sizeof(cl_mem), &buf_A);
    clSetKernelArg(kernel, 1, sizeof(cl_mem), &buf_x);
    clSetKernelArg(kernel, 2, sizeof(cl_mem), &buf_y);
    clSetKernelArg(kernel, 3, sizeof(int), &M);
    clSetKernelArg(kernel, 4, sizeof(int), &K);

    /* 1D work-groups of 256 threads */
    size_t local  = 256;
    size_t global = ((M + 255) / 256) * 256;

    cl_event event;
    cl_int err = clEnqueueNDRangeKernel(g_gpu.queue, kernel, 1,
                                         NULL, &global, &local, 0, NULL, &event);
    if (err == CL_SUCCESS) {
        clWaitForEvents(1, &event);

        cl_ulong t_start = 0, t_end = 0;
        clGetEventProfilingInfo(event, CL_PROFILING_COMMAND_START,
                                 sizeof(cl_ulong), &t_start, NULL);
        clGetEventProfilingInfo(event, CL_PROFILING_COMMAND_END,
                                 sizeof(cl_ulong), &t_end, NULL);
        g_gpu_last_kernel_ns = t_end - t_start;

        clReleaseEvent(event);
    }

    nc_gpu_download(buf_y, y, bytes_y);
    nc_gpu_free(buf_A);
    nc_gpu_free(buf_x);
    nc_gpu_free(buf_y);
}
