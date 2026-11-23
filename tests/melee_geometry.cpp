#include "headers/melee_geometry.h"
#include <cassert>
#include <cstdint>
#include <limits>
#include <random>
#include <stdexcept>

#ifdef NDEBUG
#error Build this self-check with assertions enabled.
#endif

namespace {

using MeleeGeometry::Body;
using MeleeGeometry::Distance;
using MeleeGeometry::BasicGeometryInRange;

// Independent literal reference transcribed from 0x6EB180 and the native branch
// sequence; no production table/helper is shared with this oracle.
int64_t Reference(Body a, Body b) {
    const int table[64] = {
        -1,-1,-1,0,2,4,6,8, -1,-1,0,1,2,4,6,8,
        -1,0,0,2,3,5,7,8, 0,1,2,2,4,5,7,8,
        2,2,3,4,5,6,7,9, 4,4,5,5,6,7,8,9,
        6,6,7,7,7,8,10,10, 8,8,8,8,9,9,10,11,
    };
    int64_t x = int64_t(a.x)-b.x, y = int64_t(a.y)-b.y;
    if (x < 0) x = -x;
    if (y < 0) y = -y;
    if (x <= 7 && y <= 7 && a.sizeX <= 3 && b.sizeX <= 3) {
        int result = table[y*8+x];
        if (result < 0) return 0;
        if (a.sizeX == 3) --result;
        else if (b.sizeX == 3) --result;
        if (result < 0) result = 0;
        if (a.sizeX <= 1) return result+1;
        if (b.sizeX <= 1) return result+1;
        return result;
    }
    const int removed = (a.sizeX >> 1)+(b.sizeX >> 1);
    x -= removed;
    y -= removed;
    if (x < 0) x = 0;
    if (y < 0) y = 0;
    if (x > y) return x+x+y;
    return y+y+x;
}

template<class Exception, class F>
void Throws(F fn) {
    bool caught = false;
    try { fn(); } catch (const Exception&) { caught = true; }
    assert(caught);
}

void CheckTableAndSizes() {
    for (int sizeA = 0; sizeA <= 127; ++sizeA) {
        for (int sizeB = 0; sizeB <= 127; ++sizeB) {
            for (int y = 0; y < 8; ++y) {
                for (int x = 0; x < 8; ++x) {
                    const Body a = {0,0,sizeA}, b = {x,y,sizeB};
                    const int64_t expected = Reference(a,b);
                    assert(Distance(a,b) == expected);
                    assert(Distance(b,a) == expected);
                    assert(Distance(a,{y,x,sizeB}) == expected);
                }
            }
        }
    }
}

void CheckNativeExamples() {
    const Body player = {0,0,2};
    assert(Distance(player,{3,0,2}) == 0);
    assert(Distance(player,{3,1,2}) == 1);
    assert(Distance(player,{4,3,2}) == 4);
    assert(BasicGeometryInRange(player,{3,1,2},0,0));
    assert(!BasicGeometryInRange(player,{4,0,2},0,0));
    assert(BasicGeometryInRange(player,{4,0,2},0,1));
    assert(!BasicGeometryInRange(player,{4,2,2},0,1));
    assert(BasicGeometryInRange(player,{5,0,2},0,3));
    assert(BasicGeometryInRange(player,{4,3,2},0,3));
    assert(!BasicGeometryInRange(player,{5,2,2},0,3));
    assert(!BasicGeometryInRange(player,{4,4,2},0,3));
    assert(BasicGeometryInRange({0,0,3},{4,4,2},0,3));
    assert(Distance({0,0,0},{2,0,1}) == 0); // Negative table entry returns before small-size adjustment.
    assert(Distance({0,0,3},{3,0,0}) == 1); // Clamp precedes the <=1-size addition.
    assert(Distance(player,{7,0,2}) == 8);
    assert(Distance(player,{8,0,2}) == 12); // Native fallback begins at exactly eight.
    assert(Distance(player,{8,8,2}) == 18);
    assert(Distance({0,0,4},{7,0,2}) == 8); // Size four selects fallback even in the short window.
    assert(Distance({-100,-200,2},{-96,-197,2}) == 4);
    assert(Distance({-96,-197,2},{-100,-200,2}) == 4);
    assert(Distance({-10,30,3},{20,-10,2}) == Reference({-10,30,3},{20,-10,2}));
    assert(BasicGeometryInRange(player,player,0,0));
}

void CheckRandomReference() {
    std::mt19937 random(0x114D);
    std::uniform_int_distribution<int32_t> coordinate(-512,512), fullCoordinate(
        (std::numeric_limits<int32_t>::min)(),(std::numeric_limits<int32_t>::max)());
    std::uniform_int_distribution<int> size(0,127), range(0,254), extension(0,3);
    for (int i = 0; i < 5000; ++i) {
        const Body a = {coordinate(random),coordinate(random),size(random)};
        const Body b = {coordinate(random),coordinate(random),size(random)};
        const int64_t expected = Reference(a,b);
        assert(Distance(a,b) == expected);
        const int r = range(random), extra = extension(random);
        const bool inRange = expected == 0 ? true : expected <= int64_t(r)+1+extra;
        assert(BasicGeometryInRange(a,b,r,extra) == inRange);
    }
    int overflowed = 0, represented = 0;
    for (int i = 0; i < 2000; ++i) {
        const Body a = {fullCoordinate(random),fullCoordinate(random),size(random)};
        const Body b = {fullCoordinate(random),fullCoordinate(random),size(random)};
        const int64_t expected = Reference(a,b);
        if (expected > (std::numeric_limits<int32_t>::max)()) {
            Throws<std::overflow_error>([&] { Distance(a,b); });
            ++overflowed;
        } else {
            assert(Distance(a,b) == expected);
            ++represented;
        }
    }
    assert(overflowed > 0 && represented > 0);
}

void CheckValidationAndBounds() {
    const Body point = {0,0,0};
    for (int size : {-1,128,(std::numeric_limits<int32_t>::min)(),(std::numeric_limits<int32_t>::max)()}) {
        Throws<std::invalid_argument>([&] { Distance({0,0,size},point); });
        Throws<std::invalid_argument>([&] { Distance(point,{0,0,size}); });
        Throws<std::invalid_argument>([&] { BasicGeometryInRange({0,0,size},point,0,0); });
    }
    for (int range : {-1,255,1000})
        Throws<std::invalid_argument>([&] { BasicGeometryInRange(point,point,range,0); });
    for (int extension : {-1,4,1000})
        Throws<std::invalid_argument>([&] { BasicGeometryInRange(point,point,0,extension); });
    assert(Distance(point,{1073741823,1,0}) == (std::numeric_limits<int32_t>::max)());
    Throws<std::overflow_error>([&] { Distance(point,{1073741824,0,0}); });
    const int32_t low = (std::numeric_limits<int32_t>::min)(), high = (std::numeric_limits<int32_t>::max)();
    Throws<std::overflow_error>([&] { Distance({low,low,0},{high,high,0}); });
    Throws<std::overflow_error>([&] { BasicGeometryInRange({low,0,0},{high,0,0},254,3); });
    assert(Distance({low,high,127},{low+1,high-1,127}) == 0);
}

}

int main() {
    CheckTableAndSizes();
    CheckNativeExamples();
    CheckRandomReference();
    CheckValidationAndBounds();
}
