# make        builds nsz-unpack.elf with the ps5-payload-dev SDK (PS5_PAYLOAD_SDK)
# make check  builds the unpacker for this computer and runs its tests; needs no SDK

ELF   := nsz-unpack.elf
BUILD ?= build

ZSTD_VERSION := 1.5.7
ZSTD_SHA256  := eb33e51f49a15e023950cd7825ca74a4a2b43db8354825ac24fc1b7ee09e6fa3
ZSTD         := $(BUILD)/zstd-$(ZSTD_VERSION)
ZSTD_SOURCES  = $(ZSTD)/lib/common/*.c $(ZSTD)/lib/decompress/*.c

CFLAGS       := -Wall -Wextra -Werror -O2 -maes -I$(ZSTD)/lib
CFLAGS       += -DZSTD_DISABLE_ASM
UNPACKER     := nsz.c ncz.c sections.c stream.c aes_ctr.c sha256.c
CONSOLE_ONLY := main.c job.c status.c
HEADERS      := $(wildcard *.h)

all: $(ELF)

ifneq ($(MAKECMDGOALS),check)
ifdef PS5_PAYLOAD_SDK
    include $(PS5_PAYLOAD_SDK)/toolchain/prospero.mk
else
    $(error PS5_PAYLOAD_SDK is undefined)
endif
endif

$(ELF): $(CONSOLE_ONLY) $(UNPACKER) $(HEADERS) $(ZSTD)
	$(CC) $(CFLAGS) -o $@ $(CONSOLE_ONLY) $(UNPACKER) $(ZSTD_SOURCES) -lkernel_sys

check: $(BUILD)/unpack_test
	$<

$(BUILD)/unpack_test: tests/unpack_test.c job.c status.c $(UNPACKER) $(HEADERS) $(ZSTD)
	$(CC) $(CFLAGS) -I. -o $@ tests/unpack_test.c job.c status.c $(UNPACKER) $(ZSTD_SOURCES)

$(ZSTD):
	mkdir -p $(BUILD)
	curl -fsSL -o $@.tar.gz https://github.com/facebook/zstd/releases/download/v$(ZSTD_VERSION)/$(notdir $@).tar.gz
	echo "$(ZSTD_SHA256)  $@.tar.gz" | sha256sum -c
	tar -xzf $@.tar.gz -C $(BUILD)

clean:
	rm -rf $(ELF) $(BUILD)

.PHONY: all check clean
