#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

struct llama_model;
struct llama_context;
struct astrolabe_chat;

// Messages and tools use the OpenAI chat format. A null result means the
// template cannot handle this request. The model must outlive the turn.
struct astrolabe_chat *astrolabe_chat_create(
    const struct llama_model *model, const char *messages_json, const char *tools_json, bool thinking);
void astrolabe_chat_free(struct astrolabe_chat *turn);

// For multimodal input, mtmd needs the rendered text with image markers.
const char *astrolabe_chat_prompt(struct astrolabe_chat *turn);

// The turn owns the prompt token buffer. Input parts are tokenized without special tokens.
const int32_t *astrolabe_chat_tokenize(struct astrolabe_chat *turn, size_t *count);

// Sample and accept one token with the template's grammar, or return -1 on failure.
int32_t astrolabe_chat_sample(struct astrolabe_chat *turn, struct llama_context *context);

// Feed token pieces including special tokens, excluding the end-of-generation token.
// Returns a JSON text delta or null if nothing new is ready. Copy it before the next feed.
const char *astrolabe_chat_feed(struct astrolabe_chat *turn, const char *bytes, size_t count, int32_t token);
bool astrolabe_chat_stopped(struct astrolabe_chat *turn);

// Returns the complete assistant message, including any calls, or null on failure.
// The returned string is valid until the turn is freed.
const char *astrolabe_chat_finish(struct astrolabe_chat *turn);

#ifdef __cplusplus
}
#endif
