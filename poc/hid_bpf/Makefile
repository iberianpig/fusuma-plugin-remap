CLANG ?= clang
MULTIARCH ?= $(shell $(CC) -print-multiarch)
MELOCORE ?= melocore
OBJECT = build/remap.bpf.o

.PHONY: generate
generate: $(OBJECT)
	"$(MELOCORE)" gen $(OBJECT) --out .

$(OBJECT): src/remap.bpf.c
	mkdir -p build
	$(CLANG) $(CPPFLAGS) -O2 -g -fdebug-compilation-dir=. -target bpfel $(if $(MULTIARCH),-I/usr/include/$(MULTIARCH)) -c $< -o $@
