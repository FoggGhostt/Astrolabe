#include "astrolabe-chat.h"
#include "chat.h"
#include "log.h"
#include "sampling.h"

#include <memory>
#include <string>

namespace {

using sampler_ptr = std::unique_ptr<common_sampler, decltype(&common_sampler_free)>;

common_chat_templates_inputs make_inputs(const char *messages, const char *tools, bool thinking) {
    common_chat_templates_inputs inputs;
    inputs.messages = common_chat_msgs_parse_oaicompat(common_json::parse(messages));
    inputs.tools = common_chat_tools_parse_oaicompat(common_json::parse(tools));
    inputs.enable_thinking = thinking;
    inputs.reasoning_format = COMMON_REASONING_FORMAT_DEEPSEEK;
    return inputs;
}

sampler_ptr make_sampler(const llama_model *model, const common_chat_session &session) {
    common_params_sampling sampling;
    session.apply_sampling(sampling);
    sampling.samplers = {COMMON_SAMPLER_TYPE_TOP_K, COMMON_SAMPLER_TYPE_TOP_P, COMMON_SAMPLER_TYPE_TEMPERATURE};
    sampling.top_k = 40;
    sampling.top_p = 0.9f;
    sampling.temp = 0.7f;
    if (!session.thinking_start_tag().empty() && !session.thinking_end_tags().empty()) {
        const auto *vocab = llama_model_get_vocab(model);
        sampling.reasoning_budget_start = common_tokenize(vocab, session.thinking_start_tag(), false, true);
        for (const auto &tag : session.thinking_end_tags()) {
            sampling.reasoning_budget_end.push_back(common_tokenize(vocab, tag, false, true));
        }
    }
    return {common_sampler_init(model, sampling), common_sampler_free};
}

} // namespace

struct astrolabe_chat {
    const llama_vocab *vocab;
    common_chat_session session;
    sampler_ptr sampler;
    llama_tokens tokens;
    common_chat_input generated;
    size_t flushed = 0;
    size_t pending_count = 0;
    std::string content;
    std::string reasoning;
    std::string output;
    bool stopped = false;
    bool finished = false;

    astrolabe_chat(const llama_model *model, const common_chat_templates *templates,
                   const common_chat_templates_inputs &inputs)
        : vocab(llama_model_get_vocab(model)),
          session(templates, vocab, inputs),
          sampler(make_sampler(model, session)) {}

    // Keep an unfinished stop marker in the pending chunk across token boundaries.
    bool waiting_for_stop() {
        bool partial = false;
        for (const auto &stop : session.additional_stops()) {
            const auto index = generated.text.find(stop, flushed);
            if (index != std::string::npos) {
                generated.truncate(index);
                stopped = true;
                return true;
            }
            for (size_t n = 1; n < stop.size() && n <= generated.size() - flushed; ++n) {
                if (generated.text.compare(generated.size() - n, n, stop, 0, n) == 0) {
                    partial = true;
                    break;
                }
            }
        }
        return partial;
    }

    const char *flush_delta() {
        // The PEG parser revisits the accumulated response. Batch a few tokens
        // and serialize only the newly committed text, never partial calls.
        auto chunk = generated.substr(flushed);
        flushed = generated.size();
        pending_count = 0;
        const auto &msg = session.feed(chunk);
        if (msg.content.compare(0, content.size(), content) != 0 ||
            msg.reasoning_content.compare(0, reasoning.size(), reasoning) != 0) return nullptr;
        if (msg.content.size() == content.size() && msg.reasoning_content.size() == reasoning.size()) return nullptr;
        output = common_json{
            {"content", msg.content.substr(content.size())},
            {"reasoning_content", msg.reasoning_content.substr(reasoning.size())}
        }.dump();
        content = msg.content;
        reasoning = msg.reasoning_content;
        return output.c_str();
    }

    bool complete_call() const {
        // common_chat_session::finish is lenient with a truncated tool suffix.
        // Verify the exact generated tokens against the strict template parser
        // before exposing a call that may trigger an external action.
        auto text = common_chat_input_tokenize(vocab, session.generation_prompt());
        text.append(generated);
        common_peg_parse_context context(std::move(text.text), std::move(text.tokens), COMMON_PEG_PARSE_FLAG_COMPLETE);
        const auto result = session.parser().parse(context);
        return result.success() && result.end == context.input.size();
    }
};

astrolabe_chat *astrolabe_chat_create(const llama_model *model, const char *messages_json,
                                     const char *tools_json, bool thinking) {
    if (!model || !messages_json || !tools_json) return nullptr;
    try {
        // common/chat logs unparsed model output on errors. It may include private tool data.
        // All turns are created on the app's serial inference queue.
        common_log_set_verbosity_thold(-1);
        auto inputs = make_inputs(messages_json, tools_json, thinking);
        auto templates = common_chat_templates_init(model, "");
        if (!templates || !common_chat_templates_was_explicit(templates.get())) return nullptr;
        if (!inputs.tools.empty()) {
            const auto caps = common_chat_templates_get_caps(templates.get());
            if (!caps.at("supports_tools").get<bool>() || !caps.at("supports_tool_calls").get<bool>()) return nullptr;
        }
        return new astrolabe_chat(model, templates.get(), inputs);
    } catch (...) {
        return nullptr;
    }
}

void astrolabe_chat_free(astrolabe_chat *turn) {
    delete turn;
}

const char *astrolabe_chat_prompt(astrolabe_chat *turn) {
    if (!turn) return nullptr;
    try {
        turn->output = turn->session.prompt().str();
        return turn->output.c_str();
    } catch (...) {
        return nullptr;
    }
}

const int32_t *astrolabe_chat_tokenize(astrolabe_chat *turn, size_t *count) {
    if (!count) return nullptr;
    *count = 0;
    if (!turn) return nullptr;
    try {
        llama_tokens tokens;
        if (llama_vocab_get_add_bos(turn->vocab)) tokens.push_back(llama_vocab_bos(turn->vocab));
        for (const auto &part : turn->session.prompt().parts) {
            if (part.text.empty()) continue;
            auto ids = common_tokenize(turn->vocab, part.text, false, !part.is_input());
            tokens.insert(tokens.end(), ids.begin(), ids.end());
        }
        if (llama_vocab_get_add_eos(turn->vocab)) tokens.push_back(llama_vocab_eos(turn->vocab));
        turn->tokens = std::move(tokens);
        *count = turn->tokens.size();
        return turn->tokens.data();
    } catch (...) {
        return nullptr;
    }
}

int32_t astrolabe_chat_sample(astrolabe_chat *turn, llama_context *context) {
    if (!turn || !context || turn->finished || turn->stopped) return LLAMA_TOKEN_NULL;
    try {
        const auto token = common_sampler_sample(turn->sampler.get(), context, -1);
        common_sampler_accept(turn->sampler.get(), token, true);
        return token;
    } catch (...) {
        return LLAMA_TOKEN_NULL;
    }
}

const char *astrolabe_chat_feed(astrolabe_chat *turn, const char *bytes, size_t count, int32_t token) {
    if (!turn || !bytes || turn->finished || turn->stopped) return nullptr;
    try {
        turn->generated.append(std::string(bytes, count), token);
        ++turn->pending_count;
        if (turn->waiting_for_stop() || turn->pending_count < 8) return nullptr;
        return turn->flush_delta();
    } catch (...) {
        // A prefix may be incomplete until the next token closes a marker or UTF-8 sequence.
        return nullptr;
    }
}

bool astrolabe_chat_stopped(astrolabe_chat *turn) {
    return turn && turn->stopped;
}

const char *astrolabe_chat_finish(astrolabe_chat *turn) {
    if (!turn || turn->finished) return nullptr;
    turn->finished = true;
    try {
        const auto &msg = turn->session.finish(turn->generated.substr(turn->flushed));
        if (!msg.tool_calls.empty() && !turn->complete_call()) return nullptr;
        for (const auto &call : msg.tool_calls) {
            if (call.name.empty() || !common_json::parse(call.arguments).is_object()) return nullptr;
        }
        auto result = msg.to_json_oaicompat();
        result["reasoning_content"] = msg.reasoning_content;
        turn->output = result.dump();
        return turn->output.c_str();
    } catch (...) {
        return nullptr;
    }
}
