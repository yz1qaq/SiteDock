.DEFAULT_GOAL := help
.PHONY: help build app install run open stop restart test ui-test verify package scan icon
INSTALL_DIR ?= /Applications
APP_PATH = $(INSTALL_DIR)/SiteDock.app

help:
	@printf '%s\n' 'make run       编译、安装并打开 SiteDock' 'make open      打开已安装的应用' 'make stop      正常退出并停止托管服务' 'make restart   退出后重新编译并启动' 'make build     编译正式版本' 'make app       打包并本机签名' 'make package   导出 zip' 'make scan      只读扫描，可指定 ROOT=目录' 'make test      扫描、启停和 Chrome 检验' 'make ui-test   在临时项目库测试 Mac 窗口' 'make verify    全部检验与打包'

build:
	swift build -c release --product SiteDock

app: build
	@./scripts/bundle.sh build

install: app
	@./scripts/bundle.sh install "$(INSTALL_DIR)"

run:
	@if ! /usr/bin/pgrep -f "^$(INSTALL_DIR)/SiteDock[.]app/Contents/MacOS/SiteDock([[:space:]]|$$)" >/dev/null; then \
		$(MAKE) install; \
	fi
	@open "$(APP_PATH)"

open:
	@open "$(APP_PATH)"

stop:
	@swift scripts/stop.swift

restart: stop
	@$(MAKE) run

test:
	swift run ScannerChecks
	swift run RunnerChecks
	swift run CoreChecks

ui-test:
	@./scripts/ui-test.sh

verify:
	@$(MAKE) test
	@$(MAKE) ui-test
	@$(MAKE) package

package: app
	@ditto -c -k --keepParent --sequesterRsrc "dist/SiteDock.app" "dist/SiteDock-macOS-$$(uname -m).zip"
	@unzip -tqq "dist/SiteDock-macOS-$$(uname -m).zip"

ROOT ?= $(HOME)
scan:
	@swift run ScannerChecks --scan "$(ROOT)"

icon:
	@mkdir -p .build/tools
	swiftc -O Sources/SiteDock/Color.swift Sources/SiteDock/SiteDockMark.swift scripts/Icon.swift -o .build/tools/SiteDockIcon
	@.build/tools/SiteDockIcon .build/tools/AppIcon.iconset
	@iconutil -c icns .build/tools/AppIcon.iconset -o Resources/AppIcon.icns
	@cp .build/tools/AppIcon.iconset/icon_512x512@2x.png Resources/SiteDock.png
	@cp .build/tools/AppIcon.iconset/icon_128x128.png docs/icon.png
