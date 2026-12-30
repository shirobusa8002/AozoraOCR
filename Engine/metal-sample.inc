// Included only in the worker's private copy of ggml-metal-context.m.
// A separate command buffer per encoded op (including any fused nodes)
// deliberately changes scheduling. These times are for ranking ops only.
#include "metal-bridge.h"

static enum ggml_status aozora_sample_chunk(ggml_metal_t ctx, struct ggml_cgraph * gf,
                                           id<MTLCommandQueue> queue, int first, int end) {
    int i = first;
    while (i < end) {
        struct ggml_tensor * node = gf->nodes[i];
        // Match the non-empty indices used by ggml_metal_op_init.
        if (ggml_op_is_empty(node->op) || ggml_is_empty(node) ||
            !(node->flags & GGML_TENSOR_FLAG_COMPUTE)) {
            ++i;
            continue;
        }
        @autoreleasepool {
            id<MTLCommandBuffer> buffer = [queue commandBufferWithUnretainedReferences];
            if (!buffer) { return GGML_STATUS_FAILED; }
            ggml_metal_op_t encoder = ggml_metal_op_init(ctx->dev, buffer, gf, ctx->finfo,
                                                         i, end, ctx->use_concurrency, false, ctx->debug_graph);
            aozora_begin_op();
            const int consumed = ggml_metal_op_encode(encoder, 0);
            ggml_metal_op_free(encoder);
            if (consumed <= 0) { return GGML_STATUS_FAILED; }
            [buffer commit];
            [buffer waitUntilCompleted];
            if (buffer.status != MTLCommandBufferStatusCompleted) {
                ctx->has_error = true;
                return GGML_STATUS_FAILED;
            }
            const struct ggml_tensor * a = node->src[0];
            const struct ggml_tensor * b = node->src[1];
            aozora_record_gpu(ggml_op_name(node->op), a ? ggml_type_name(a->type) : "none",
                              a ? a->ne : NULL, b ? b->ne : NULL, consumed,
                              a && node->op == GGML_OP_MUL_MAT ? ggml_nbytes(a) : 0,
                              buffer.GPUStartTime, buffer.GPUEndTime);
            int remaining = consumed;
            while (i < end && remaining > 0) {
                const struct ggml_tensor * next = gf->nodes[i++];
                if (!ggml_op_is_empty(next->op) && !ggml_is_empty(next)) { --remaining; }
            }
            if (remaining != 0) { return GGML_STATUS_FAILED; }
        }
    }
    return GGML_STATUS_SUCCESS;
}
