SWIFT_FLAGS = -O -framework Metal -framework MetalPerformanceShaders -framework CoreVideo -framework CoreGraphics -framework ImageIO -framework AVFoundation -framework CoreMedia
GEN_FLAGS = -O -framework CoreGraphics -framework CoreText -framework ImageIO -framework UniformTypeIdentifiers

.PHONY: build assets demo bench compare clean

build:
	@mkdir -p bin
	swiftc $(SWIFT_FLAGS) src/metalcut.swift -o bin/metalcut

assets:
	@mkdir -p bin
	swiftc $(GEN_FLAGS) scripts/gen_demo.swift -o bin/gen_demo
	./bin/gen_demo demo-assets

demo: build assets
	@mkdir -p out
	./bin/metalcut demo-assets/demo-plan.json out/demo-5min.mp4

bench: build assets
	chmod +x scripts/bench.sh
	./scripts/bench.sh

compare: build assets
	chmod +x scripts/compare-ffmpeg.sh
	./scripts/compare-ffmpeg.sh

clean:
	rm -rf bin out demo-assets
