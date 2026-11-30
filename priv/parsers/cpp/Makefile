BINARY   := metastatic-cpp-parser
SOURCES  := main.cpp
LDFLAGS  := -lclang

# ---------- Detect highest supported C++ standard ----------
# Probe from newest to oldest; first one the compiler accepts wins.
CXX_STD := $(shell for s in c++26 c++23 c++20 c++17; do \
  echo 'int main(){}' | $(CXX) -std=$$s -x c++ -fsyntax-only - 2>/dev/null && echo $$s && break; \
done)
CXX_STD := $(or $(CXX_STD),c++17)

CXXFLAGS := -std=$(CXX_STD) -O3 -Wall -Wextra -DMETASTATIC_CXX_STD=\"-std=$(CXX_STD)\"

# ---------- Locate LLVM/Clang development headers ----------
# Try llvm-config first; fall back to pkg-config; fall back to defaults.
LLVM_CONFIG := $(shell which llvm-config 2>/dev/null)
ifneq ($(LLVM_CONFIG),)
  CXXFLAGS += $(shell $(LLVM_CONFIG) --cxxflags 2>/dev/null | tr ' ' '\n' | grep -E '^-I' | tr '\n' ' ')
  LDFLAGS  += -L$(shell $(LLVM_CONFIG) --libdir 2>/dev/null)
  CLANG_FOUND := 1
else
  PKG_CONFIG := $(shell which pkg-config 2>/dev/null)
  ifneq ($(PKG_CONFIG),)
    _PKG := $(shell $(PKG_CONFIG) --exists libclang 2>/dev/null && echo yes)
    ifeq ($(_PKG),yes)
      CXXFLAGS += $(shell $(PKG_CONFIG) --cflags libclang 2>/dev/null)
      LDFLAGS  += $(shell $(PKG_CONFIG) --libs libclang 2>/dev/null)
      CLANG_FOUND := 1
    endif
  endif
endif

# Probe for the header even when flags were found (catches broken installs).
CLANG_HEADER_CHECK := $(shell printf '\043include <clang-c/Index.h>' | \
  $(CXX) $(CXXFLAGS) -x c++ -fsyntax-only - 2>/dev/null && echo ok)

ifneq ($(CLANG_HEADER_CHECK),ok)
  CLANG_FOUND :=
endif

# ---------- Platform-specific install hints ----------
define INSTALL_HINT

  ERROR: LLVM/Clang development headers (clang-c/Index.h) not found.

  Install the libclang development package for your platform:

    Ubuntu / Debian  :  sudo apt install libclang-dev
    Fedora / RHEL    :  sudo dnf install clang-devel
    Arch Linux       :  sudo pacman -S clang
    macOS (Homebrew) :  brew install llvm
                        (then: export PATH="$$(brew --prefix llvm)/bin:$$PATH")
    macOS (Xcode)    :  xcode-select --install
    Windows (MSYS2)  :  pacman -S mingw-w64-x86_64-clang

  After installing, re-run: make

endef
export INSTALL_HINT

.PHONY: all clean check-clang

all: check-clang bin/$(BINARY)

check-clang:
ifndef CLANG_FOUND
	@echo "$$INSTALL_HINT" >&2
	@exit 1
endif

bin/$(BINARY): $(SOURCES)
	@mkdir -p bin
	$(CXX) $(CXXFLAGS) -o $@ $< $(LDFLAGS)

clean:
	rm -rf bin
