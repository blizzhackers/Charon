#pragma once
#include <cstddef>
#include <cstdint>

namespace Game {

// Active only around the Lua binding's synchronous sender call, on its thread.
class MercenaryEquipSend {
    inline static thread_local MercenaryEquipSend* active = nullptr;
    MercenaryEquipSend* previous = active;
    bool seen = false, accepted = false, ambiguous = false;

public:
    MercenaryEquipSend() { active = this; }
    ~MercenaryEquipSend() { active = previous; }
    MercenaryEquipSend(const MercenaryEquipSend&) = delete;
    MercenaryEquipSend& operator=(const MercenaryEquipSend&) = delete;

    static MercenaryEquipSend* Match(const uint8_t* packet, size_t size) {
        if (active && packet && size == 3 && packet[0] == 0x61 && !packet[1] && !packet[2]) return active;
        return nullptr;
    }

    void Complete(bool sent) {
        if (seen) ambiguous = true;
        else {
            seen = true;
            accepted = sent;
        }
    }

    const char* Status() const {
        if (ambiguous) return "ambiguous";
        if (!seen) return "not_seen";
        return accepted ? "accepted" : "rejected";
    }
};

}
