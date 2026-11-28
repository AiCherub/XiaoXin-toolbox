# Builds ThinkBookVPC.kext without an Xcode project. Needs Xcode (or CLT with the macOS SDK).
SDK     := $(shell xcrun --sdk macosx --show-sdk-path)
KERNEL  := $(SDK)/System/Library/Frameworks/Kernel.framework/Headers
OUT     := build/ThinkBookVPC.kext
BIN     := $(OUT)/Contents/MacOS/ThinkBookVPC

CFLAGS  := -arch x86_64 -mmacosx-version-min=12.0 -isysroot $(SDK) -I$(KERNEL) \
           -mkernel -fno-builtin -fno-common \
           -DKERNEL -DKERNEL_PRIVATE -DDRIVER_PRIVATE -DAPPLE -DNeXT -O2 -Wall
CXXFLAGS := $(CFLAGS) -std=gnu++17 -fno-rtti -fno-exceptions -fapple-kext
LDFLAGS := -arch x86_64 -mmacosx-version-min=12.0 -isysroot $(SDK) -nostdlib \
           -Xlinker -kext -Xlinker -export_dynamic -lkmod -lkmodc++ -lcc_kext

all: $(BIN)

build/%.o: %.cpp ThinkBookVPC.hpp
	@mkdir -p build
	xcrun clang++ $(CXXFLAGS) -c $< -o $@

build/%.o: %.c
	@mkdir -p build
	xcrun clang $(CFLAGS) -c $< -o $@

$(BIN): build/ThinkBookVPC.o build/kmod_info.o Info.plist
	@mkdir -p $(OUT)/Contents/MacOS
	cp Info.plist $(OUT)/Contents/Info.plist
	xcrun clang++ $(LDFLAGS) build/ThinkBookVPC.o build/kmod_info.o -o $@
	codesign -f -s - $(OUT)
	@echo "Built $(OUT)"

clean:
	rm -rf build

.PHONY: all clean
