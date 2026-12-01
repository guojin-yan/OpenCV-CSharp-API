// Bounded regression probe for protobuf MessageSet duplicate-tag handling.
// Cases follow the behavior specified by protobuf's BSD-3-Clause upstream fix:
// https://github.com/protocolbuffers/protobuf/commit/0299c03005fbfe086d8394fb7a873a8a21fe327f
#include <google/protobuf/descriptor.h>
#include <google/protobuf/descriptor.pb.h>
#include <google/protobuf/dynamic_message.h>
#include <google/protobuf/io/coded_stream.h>
#include <google/protobuf/unknown_field_set.h>
#include <google/protobuf/wire_format.h>

#include <cstdint>
#include <iostream>
#include <memory>
#include <stdexcept>
#include <string>
#include <vector>

namespace pb = google::protobuf;

static std::string Varint(std::uint32_t value) {
    std::string bytes;
    while (value >= 128) {
        bytes.push_back(static_cast<char>((value & 127) | 128));
        value >>= 7;
    }
    bytes.push_back(static_cast<char>(value));
    return bytes;
}

static std::string Type(std::uint32_t value) {
    return std::string(1, '\x10') + Varint(value);
}

static std::string Payload(const std::string& value) {
    return std::string(1, '\x1a') + Varint(static_cast<std::uint32_t>(value.size())) + value;
}

struct Case {
    std::string name;
    std::string body;
    std::uint32_t expected_type;
    std::string expected_payload;
};

int main() {
    GOOGLE_PROTOBUF_VERIFY_VERSION;
    pb::FileDescriptorProto file;
    file.set_name("bounded_messageset_probe.proto");
    file.set_syntax("proto2");
    auto* message = file.add_message_type();
    message->set_name("ProbeMessageSet");
    message->mutable_options()->set_message_set_wire_format(true);
    auto* extension_range = message->add_extension_range();
    extension_range->set_start(4);
    extension_range->set_end(536870912);
    pb::DescriptorPool pool;
    const auto* built = pool.BuildFile(file);
    if (built == nullptr) throw std::runtime_error("Probe descriptor rejected");
    pb::DynamicMessageFactory factory(&pool);
    const auto* prototype = factory.GetPrototype(built->message_type(0));
    if (prototype == nullptr) throw std::runtime_error("Probe prototype missing");

    const auto id = Type(100);
    const auto other_id = Type(200);
    const std::string first(4096, 'A');
    const std::string second(4096, 'B');
    const auto payload = Payload(first);
    const auto other_payload = Payload(second);
    std::vector<Case> cases = {
        {"type_then_payload", id + payload, 100, first},
        {"payload_then_type", payload + id, 100, first},
        {"duplicate_type_before_payload", id + other_id + payload, 100, first},
        {"duplicate_type_after_payload", id + payload + other_id, 100, first},
        {"payload_then_duplicate_type", payload + id + other_id, 100, first},
        {"type_then_duplicate_payload", id + payload + other_payload, 100, first},
        {"payload_type_payload", payload + id + other_payload, 100, first},
        {"duplicate_payload_before_type", payload + other_payload + id, 100, first},
    };
    std::string amplified = Payload(std::string(32768, 'M'));
    for (int i = 0; i < 64; ++i) amplified += id;
    cases.push_back({"payload_then_64_type_tags", amplified, 100, std::string(32768, 'M')});

    unsigned failures = 0;
    std::cout << "{\"schemaVersion\":1,\"protobufVersion\":" << GOOGLE_PROTOBUF_VERSION
              << ",\"rows\":[";
    bool first_row = true;
    for (const auto& test : cases) {
        const auto bytes = std::string(1, '\x0b') + test.body + std::string(1, '\x0c');
        for (int route = 0; route < 2; ++route) {
            std::unique_ptr<pb::Message> parsed(prototype->New());
            bool success;
            if (route == 0) {
                success = parsed->ParseFromString(bytes);
            } else {
                pb::io::CodedInputStream input(
                    reinterpret_cast<const std::uint8_t*>(bytes.data()),
                    static_cast<int>(bytes.size()));
                success = pb::internal::WireFormat::ParseAndMergePartial(&input, parsed.get())
                          && input.ConsumedEntireMessage();
            }
            const auto& fields = parsed->GetReflection()->GetUnknownFields(*parsed);
            std::size_t total_payload = 0;
            for (int i = 0; i < fields.field_count(); ++i) {
                if (fields.field(i).type() == pb::UnknownField::TYPE_LENGTH_DELIMITED)
                    total_payload += fields.field(i).length_delimited().size();
            }
            const bool expected = success && fields.field_count() == 1
                && fields.field(0).type() == pb::UnknownField::TYPE_LENGTH_DELIMITED
                && fields.field(0).number() == static_cast<int>(test.expected_type)
                && fields.field(0).length_delimited() == test.expected_payload;
            if (!expected) ++failures;
            if (!first_row) std::cout << ',';
            first_row = false;
            std::cout << "{\"case\":\"" << test.name << "\",\"route\":\""
                      << (route == 0 ? "dynamic_array" : "legacy_coded_stream")
                      << "\",\"inputBytes\":" << bytes.size()
                      << ",\"parsed\":" << (success ? "true" : "false")
                      << ",\"unknownFields\":" << fields.field_count()
                      << ",\"payloadBytes\":" << total_payload
                      << ",\"messageSpaceBytes\":" << parsed->SpaceUsedLong()
                      << ",\"matchesFixedBehavior\":" << (expected ? "true" : "false") << '}';
        }
    }
    std::cout << "],\"fixedBehaviorFailures\":" << failures << "}\n";
    return failures == 0 ? 0 : 2;
}
