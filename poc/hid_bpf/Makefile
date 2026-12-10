CLANG ?= clang
MULTIARCH ?= $(shell $(CC) -print-multiarch)
MELOCORE ?= melocore
OBJECTS = build/remap.bpf.o build/hhkb_drift.bpf.o build/touchpad.bpf.o build/touch_keys.bpf.o

.PHONY: generate
generate: $(OBJECTS)
	@for object in $(OBJECTS); do "$(MELOCORE)" gen "$$object" --out . || exit; done

build/%.bpf.o: src/%.bpf.c src/hid_bpf.h
	mkdir -p build
	$(CLANG) $(CPPFLAGS) -O2 -g -fdebug-compilation-dir=. -target bpfel $(if $(MULTIARCH),-I/usr/include/$(MULTIARCH)) -c $< -o $@
