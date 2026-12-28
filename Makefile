CC = clang
CFLAGS = -fobjc-arc -Wall -Wextra -Wno-deprecated-declarations
FRAMEWORKS = -framework Cocoa -framework IOKit -framework CoreFoundation
BIN = build/M811
APP = build/M811 Configurator.app

.PHONY: all test info app
all: app
$(BIN): M811.m
	mkdir -p build
	$(CC) $(CFLAGS) $(FRAMEWORKS) M811.m -o "$(BIN)"
test: $(BIN)
	"$(BIN)" --self-test
info: $(BIN)
	"$(BIN)" --info
app: $(BIN) Info.plist
	mkdir -p "$(APP)/Contents/MacOS"
	cp Info.plist "$(APP)/Contents/Info.plist"
	cp "$(BIN)" "$(APP)/Contents/MacOS/M811"
	codesign --force --sign - "$(APP)"
	codesign --verify --strict "$(APP)"
