-- Small made-up projects, and the jumps in them. See navigation.lua.
--
-- name                 for the messages
-- needs                programs without which the project is skipped
-- server               the language server that must attach, by its name in Neovim
-- without_definitions  servers that attach too, but do not offer this
-- open                 the file to start with, if it is not the one of the first case
-- held                 the server, the first of `needs`, starts only after the first click, as
--                      on a slow machine: the file of that click is open then, too
-- no_repository        the project is no Git repository
-- files                their text by path; @ROOT@ is the folder of the project
-- directory            instead of `files`: a folder that is there already. Nothing is written,
--                      and the project is named as not checked when `open`, or one of the
--                      files in `reads`, cannot be read
-- cases                `at` is a part of a line in `file` with the clicked text between «
--                      and » (`nth_line` says which line, where several have it). The
--                      cursor has to end at one of the places in `to`. A file there that
--                      starts with * or / is outside of the project. With `list`, the
--                      picker with several definitions has to open instead; with
--                      `nothing`, the cursor has to stay, and a message says so.
--
-- Every server that the setup turns on has to be in here. An overlay adds its projects as a
-- file of this form in navigation-cases.d. Beside the projects, such a file can have
-- `absent`, a list of the programs that are optional. Then the suite fails for any other that
-- is missing, instead of skipping its project.
return {
  {
    name = "python",
    needs = { "pyright-langserver" },
    server = "pyright",
    files = {
      ["pyproject.toml"] = [[
[project]
name = 'shop'
version = '1'
]],
      ["shop/__init__.py"] = "",
      ["shop/prices.py"] = [[
"""Prices."""

TAX = 7


def with_tax(amount):
    """Add the tax."""
    return amount * (100 + TAX) / 100


class Basket:
    def total(self):
        return with_tax(1)
]],
      ["main.py"] = [[
import json
from shop import prices
from shop.prices import Basket
import veneer


def local_helper():
    return 1


if json:
    def twice():
        return 1
else:
    def twice():
        return 2

print(local_helper())
print(prices.with_tax(2))
print(Basket().total())
print(json.dumps({}))
print(veneer.polish())
print(twice())
print('nothing here')
]],
      [".venv/pyvenv.cfg"] = [[
home = /usr/bin
include-system-site-packages = false
version = 3.9.0
]],
      [".venv/lib/python3.9/site-packages/veneer/__init__.py"] = [[
def polish():
    return 'shiny'
]],
    },
    cases = {
      {
        kind = "same file",
        file = "main.py",
        at = "print(«local_helper»())",
        to = { { file = "main.py", text = "def local_helper" } },
      },
      {
        kind = "other file",
        file = "main.py",
        at = "print(prices.«with_tax»(2))",
        to = { { file = "shop/prices.py", text = "def with_tax" } },
      },
      {
        kind = "method",
        file = "main.py",
        at = "print(Basket().«total»())",
        to = { { file = "shop/prices.py", text = "def total" } },
      },
      {
        kind = "import line, module",
        file = "main.py",
        at = "from shop import «prices»",
        to = { { file = "shop/prices.py" } },
      },
      {
        kind = "import line, name",
        file = "main.py",
        at = "from shop.prices import «Basket»",
        to = { { file = "shop/prices.py", text = "class Basket" } },
      },
      {
        kind = "standard library",
        file = "main.py",
        at = "print(json.«dumps»({}))",
        to = {
          { file = "*/json/__init__.pyi", text = "def dumps" },
          { file = "*/json/__init__.py", text = "def dumps" },
        },
      },
      {
        kind = "dependency in .venv",
        file = "main.py",
        at = "print(veneer.«polish»())",
        to = {
          { file = ".venv/lib/python3.9/site-packages/veneer/__init__.py", text = "def polish" },
        },
      },
      {
        kind = "several definitions",
        file = "main.py",
        at = "print(«twice»())",
        list = true,
      },
      {
        kind = "no definition",
        file = "main.py",
        at = "print('«nothing» here')",
        nothing = true,
      },
    },
  },
  {
    name = "python script",
    needs = { "pyright-langserver" },
    server = "pyright",
    files = {
      ["tool"] = [[
#!/usr/bin/env python3
import os
import sys

sys.path.insert(0, 'lib')
import helpers


def run():
    return helpers.greet()


print(run(), os.path.join('a', 'b'))
]],
      ["lib/helpers.py"] = [[
def greet():
    return 'hi'
]],
    },
    cases = {
      {
        kind = "script without extension",
        file = "tool",
        at = "print(«run»(), os",
        to = { { file = "tool", text = "def run" } },
      },
      {
        kind = "other file (lib)",
        file = "tool",
        at = "    return helpers.«greet»()",
        to = { { file = "lib/helpers.py", text = "def greet" } },
      },
      {
        kind = "standard library",
        file = "tool",
        at = "os.path.«join»('a'",
        to = {
          { file = "*/posixpath.pyi", text = "def join" },
          { file = "*/posixpath.py", text = "def join" },
        },
      },
    },
  },
  {
    name = "shell",
    needs = { "bash-language-server" },
    server = "bashls",
    files = {
      ["bin/run"] = [[
#!/usr/bin/env bash
. "$(dirname "$0")/../lib/common.sh"
. ../lib/common.sh

local_helper() {
  echo 1
}

local_helper
shared_step now
echo "plain words"
]],
      ["lib/common.sh"] = [[
# shellcheck shell=bash
shared_step() {
  echo "$1"
}
LIMIT=3
]],
      ["lib/other.zsh"] = [[
#!/bin/zsh
zsh_only() {
  print hi
}
zsh_only
shared_step x
]],
    },
    cases = {
      {
        kind = "same file, no extension",
        file = "bin/run",
        at = "«local_helper»",
        to = { { file = "bin/run", text = "local_helper() {" } },
        nth_line = 9,
      },
      {
        kind = "other file",
        file = "bin/run",
        at = "«shared_step» now",
        to = { { file = "lib/common.sh", text = "shared_step() {" } },
      },
      {
        kind = "source line, plain path",
        file = "bin/run",
        at = ". ../lib/«common».sh",
        to = { { file = "lib/common.sh" } },
      },
    },
  },
  {
    -- The server gets two files at once here, and reads by itself only the last one.
    name = "shell, slow start",
    needs = { "bash-language-server" },
    server = "bashls",
    held = true,
    files = {
      ["bin/run"] = [[
#!/usr/bin/env bash
. ../lib/common.sh

local_helper() {
  echo 1
}

local_helper
shared_step now
]],
      ["lib/common.sh"] = [[
# shellcheck shell=bash
shared_step() {
  echo "$1"
}
]],
    },
    cases = {
      {
        kind = "same file",
        file = "bin/run",
        at = "«local_helper»",
        to = { { file = "bin/run", text = "local_helper() {" } },
        nth_line = 8,
      },
      {
        kind = "other file",
        file = "bin/run",
        at = "«shared_step» now",
        to = { { file = "lib/common.sh", text = "shared_step() {" } },
      },
    },
  },
  {
    name = "lua",
    needs = { "lua-language-server" },
    server = "lua_ls",
    files = {
      [".luarc.json"] = [[
{"runtime": {"version": "LuaJIT"}}
]],
      ["lua/shop/init.lua"] = [[
local prices = require("shop.prices")

local function local_helper()
  return 1
end

local M = {}

function M.total()
  return prices.with_tax(local_helper()) + #string.format("%d", 1)
end

-- plain words
return M
]],
      ["lua/shop/prices.lua"] = [[
local M = {}

function M.with_tax(amount)
  return amount * 1.07
end

return M
]],
    },
    cases = {
      {
        kind = "same file",
        file = "lua/shop/init.lua",
        at = "with_tax(«local_helper»())",
        to = { { file = "lua/shop/init.lua", text = "local function local_helper" } },
      },
      {
        kind = "standard library",
        file = "lua/shop/init.lua",
        at = "string.«format»(",
        to = { { file = "*/string.lua", text = "format" } },
      },
    },
  },
  {
    name = "lua plugin",
    needs = { "lua-language-server" },
    server = "lua_ls",
    files = {
      ["lua/shop/init.lua"] = [[
local prices = require("shop.prices")

local function local_helper()
  return 1
end

local M = {}

function M.total()
  return prices.with_tax(local_helper()) + #string.format("%d", 1)
end

-- plain words
return M
]],
      ["lua/shop/prices.lua"] = [[
local M = {}

function M.with_tax(amount)
  return amount * 1.07
end

return M
]],
    },
    cases = {
      {
        kind = "same file",
        file = "lua/shop/init.lua",
        at = "with_tax(«local_helper»())",
        to = { { file = "lua/shop/init.lua", text = "local function local_helper" } },
      },
      {
        kind = "other file",
        file = "lua/shop/init.lua",
        at = "prices.«with_tax»(local",
        to = { { file = "lua/shop/prices.lua", text = "function M.with_tax" } },
      },
      {
        kind = "require line",
        file = "lua/shop/init.lua",
        at = 'require("shop.«prices»")',
        to = { { file = "lua/shop/prices.lua" } },
      },
      {
        kind = "standard library",
        file = "lua/shop/init.lua",
        at = "string.«format»(",
        to = { { file = "*/string.lua", text = "format" } },
      },
    },
  },
  {
    name = "rust",
    needs = { "rust-analyzer", "cargo" },
    server = "rust-analyzer",
    files = {
      ["Cargo.toml"] = [[
[workspace]
members = ['app', 'util']
resolver = '2'
]],
      ["app/Cargo.toml"] = [[
[package]
name = 'app'
version = '0.1.0'
edition = '2021'

[dependencies]
util = { path = '../util' }
]],
      ["util/Cargo.toml"] = [[
[package]
name = 'util'
version = '0.1.0'
edition = '2021'
]],
      ["util/src/lib.rs"] = [[
/// Doubles.
pub fn double(x: i32) -> i32 {
    x * 2
}

#[macro_export]
macro_rules! shout {
    ($x:expr) => {
        println!("{}!", $x)
    };
}
]],
      ["app/src/shapes.rs"] = [[
pub struct Square {
    pub side: i32,
}

impl Square {
    pub fn area(&self) -> i32 {
        self.side * self.side
    }
}
]],
      ["app/src/main.rs"] = [[
mod shapes;

use shapes::Square;
use util::double;

fn local() -> i32 {
    1
}

fn main() {
    let s = Square { side: local() };
    let mut v = Vec::new();
    v.push(double(s.area()));
    util::shout!(v.len()); // plain words
}
]],
    },
    cases = {
      {
        kind = "same file",
        file = "app/src/main.rs",
        at = "Square { side: «local»() }",
        to = { { file = "app/src/main.rs", text = "fn local" } },
      },
      {
        kind = "other file, method",
        file = "app/src/main.rs",
        at = "v.push(double(s.«area»()))",
        to = { { file = "app/src/shapes.rs", text = "pub fn area" } },
      },
      {
        kind = "other crate of the workspace",
        file = "app/src/main.rs",
        at = "v.push(«double»(s",
        to = { { file = "util/src/lib.rs", text = "pub fn double" } },
      },
      {
        kind = "use line",
        file = "app/src/main.rs",
        at = "use shapes::«Square»;",
        to = { { file = "app/src/shapes.rs", text = "pub struct Square" } },
      },
      {
        kind = "mod line",
        file = "app/src/main.rs",
        at = "mod «shapes»;",
        to = { { file = "app/src/shapes.rs" } },
      },
      {
        kind = "macro",
        file = "app/src/main.rs",
        at = "util::«shout»!(",
        to = { { file = "util/src/lib.rs", text = "macro_rules! shout" } },
      },
      {
        kind = "standard library",
        file = "app/src/main.rs",
        at = "let mut v = Vec::«new»()",
        to = { { file = "*/alloc/src/vec/mod.rs", text = "fn new" } },
      },
    },
  },
  {
    name = "c++",
    needs = { "clangd" },
    server = "clangd",
    files = {
      ["include/calc.h"] = [[
#pragma once

/// Adds.
int add(int a, int b);

class Meter {
 public:
  int read() const;
};
]],
      ["src/calc.cpp"] = [[
#include "calc.h"

int add(int a, int b) {
  return a + b;
}

int Meter::read() const {
  return 3;
}
]],
      ["src/main.cpp"] = [[
#include <vector>

#include "calc.h"

static int local() {
  return 1;
}

int main() {
  Meter m;
  std::vector<int> v;
  v.push_back(add(local(), m.read()));
  return 0;  // plain words
}
]],
      ["compile_commands.json"] = [[
[{"directory":"@ROOT@","file":"src/main.cpp","command":"g++ -I include -c src/main.cpp"},{"directory":"@ROOT@","file":"src/calc.cpp","command":"g++ -I include -c src/calc.cpp"}]
]],
    },
    cases = {
      {
        kind = "same file",
        file = "src/main.cpp",
        at = "add(«local»(), m",
        to = { { file = "src/main.cpp", text = "static int local" } },
      },
      {
        kind = "other file, function",
        file = "src/main.cpp",
        at = "v.push_back(«add»(local",
        -- The declaration, as long as the server has not read the whole project.
        to = {
          { file = "src/calc.cpp", text = "int add" },
          { file = "include/calc.h", text = "int add" },
        },
      },
      {
        kind = "other file, method",
        file = "src/main.cpp",
        at = "m.«read»()",
        to = {
          { file = "src/calc.cpp", text = "int Meter::read" },
          { file = "include/calc.h", text = "int read" },
        },
      },
      {
        kind = "include line, own",
        file = "src/main.cpp",
        at = '#include "«calc».h"',
        to = { { file = "include/calc.h" } },
      },
      {
        kind = "include line, system",
        file = "src/main.cpp",
        at = "#include <«vector»>",
        to = { { file = "*/vector" } },
      },
      {
        kind = "standard library",
        file = "src/main.cpp",
        at = "v.«push_back»(add",
        to = {
          { file = "*/stl_vector.h", text = "push_back" },
          { file = "*/vector.h", text = "push_back" },
        },
      },
    },
  },
  {
    name = "c",
    needs = { "clangd" },
    server = "clangd",
    files = {
      ["compile_flags.txt"] = [[
-I.
]],
      ["list.h"] = [[
#ifndef LIST_H
#define LIST_H
#define LIMIT 4
int first(const int *items);
#endif
]],
      ["list.c"] = [[
#include "list.h"

int first(const int *items) {
  return items[0];
}
]],
      ["main.c"] = [[
#include <stdio.h>

#include "list.h"

static int local(void) {
  return LIMIT;
}

int main(void) {
  int items[] = {local()};
  printf("%d\n", first(items));
  return 0;
}
]],
    },
    cases = {
      {
        kind = "same file",
        file = "main.c",
        at = "{«local»()}",
        to = { { file = "main.c", text = "static int local" } },
      },
      {
        kind = "macro",
        file = "main.c",
        at = "return «LIMIT»;",
        to = { { file = "list.h", text = "#define LIMIT" } },
      },
      {
        kind = "other file, function",
        file = "main.c",
        at = "«first»(items)",
        to = { { file = "list.c", text = "int first" }, { file = "list.h", text = "int first" } },
      },
      {
        kind = "include line, own",
        file = "main.c",
        at = '#include "«list».h"',
        to = { { file = "list.h" } },
      },
      {
        kind = "standard library",
        file = "main.c",
        at = '«printf»("%d',
        to = { { file = "*/usr/include/**/*.h", text = "printf" } },
      },
    },
  },
  {
    name = "c file alone",
    needs = { "clangd" },
    server = "clangd",
    no_repository = true,
    files = {
      ["list.h"] = [[
#ifndef LIST_H
#define LIST_H
#define LIMIT 4
int first(const int *items);
#endif
]],
      ["list.c"] = [[
#include "list.h"

int first(const int *items) {
  return items[0];
}
]],
      ["main.c"] = [[
#include <stdio.h>

#include "list.h"

static int local(void) {
  return LIMIT;
}

int main(void) {
  int items[] = {local()};
  printf("%d\n", first(items));
  return 0;
}
]],
    },
    cases = {
      {
        kind = "same file",
        file = "main.c",
        at = "{«local»()}",
        to = { { file = "main.c", text = "static int local" } },
      },
      {
        kind = "macro",
        file = "main.c",
        at = "return «LIMIT»;",
        to = { { file = "list.h", text = "#define LIMIT" } },
      },
      {
        kind = "other file, function",
        file = "main.c",
        at = "«first»(items)",
        to = { { file = "list.c", text = "int first" }, { file = "list.h", text = "int first" } },
      },
      {
        kind = "include line, own",
        file = "main.c",
        at = '#include "«list».h"',
        to = { { file = "list.h" } },
      },
      {
        kind = "standard library",
        file = "main.c",
        at = '«printf»("%d',
        to = { { file = "*/usr/include/**/*.h", text = "printf" } },
      },
    },
  },
  {
    name = "cmake",
    needs = { "neocmakelsp" },
    server = "neocmake",
    files = {
      ["CMakeLists.txt"] = [[
cmake_minimum_required(VERSION 3.20)
project(shop CXX)
include(cmake/helpers.cmake)
add_subdirectory(src)
set(SHOP_NAME fine)
message(STATUS ${SHOP_NAME})
shop_warnings(app)
]],
      ["cmake/helpers.cmake"] = [[
function(shop_warnings target)
  target_compile_options(${target} PRIVATE -Wall)
endfunction()
]],
      ["src/CMakeLists.txt"] = [[
add_executable(app main.cpp)
]],
      ["src/main.cpp"] = [[
int main() { return 0; }
]],
    },
    cases = {
      {
        kind = "variable, same file",
        file = "CMakeLists.txt",
        at = "${«SHOP_NAME»}",
        to = { { file = "CMakeLists.txt", text = "set(SHOP_NAME" } },
      },
      {
        kind = "function, other file",
        file = "CMakeLists.txt",
        at = "«shop_warnings»(app)",
        to = { { file = "cmake/helpers.cmake", text = "function(shop_warnings" } },
      },
      {
        kind = "include line",
        file = "CMakeLists.txt",
        at = "include(cmake/«helpers».cmake)",
        to = { { file = "cmake/helpers.cmake" } },
      },
      {
        kind = "add_subdirectory",
        file = "CMakeLists.txt",
        at = "add_subdirectory(«src»)",
        to = { { file = "src/CMakeLists.txt" } },
      },
    },
  },
  {
    name = "markdown",
    needs = { "marksman" },
    server = "marksman",
    files = {
      ["README.md"] = [[
# Shop

See [the guide](docs/guide.md) and [setup](docs/guide.md#set-up).
Back to [the end](#the-end), or [by name][ref].
Plain words.

## The end

[ref]: docs/other.md
]],
      ["docs/guide.md"] = [[
# Guide

Text.

## Set up

More.
]],
      ["docs/other.md"] = [[
# Other
]],
    },
    cases = {
      {
        kind = "link to a file, on the path",
        file = "README.md",
        at = "](docs/«guide».md) and",
        to = { { file = "docs/guide.md" } },
      },
      {
        kind = "link to a file, on the text",
        file = "README.md",
        at = "[the «guide»](docs",
        to = { { file = "docs/guide.md" } },
      },
      {
        kind = "link to a heading elsewhere",
        file = "README.md",
        at = "(docs/guide.md#«set»-up)",
        to = { { file = "docs/guide.md", text = "## Set up" } },
      },
      {
        kind = "link to a heading here",
        file = "README.md",
        at = "(#«the»-end)",
        to = { { file = "README.md", text = "## The end" } },
      },
      {
        kind = "link by reference",
        file = "README.md",
        at = "[by name][«ref»]",
        to = {
          { file = "README.md", text = "[ref]:" },
          { file = "docs/other.md", text = "# Other" },
        },
      },
    },
  },
  {
    name = "css",
    needs = { "vscode-css-language-server" },
    server = "cssls",
    files = {
      ["style.css"] = [[
p {
  margin: var(--shade);
}
:root {
  --shade: #123;
}
a {
  color: var(--shade);
}
]],
    },
    cases = {
      {
        kind = "variable, same file",
        file = "style.css",
        at = "color: var(«--shade»)",
        to = { { file = "style.css", text = "--shade: #123" } },
      },
    },
  },
  {
    name = "yaml",
    needs = { "yaml-language-server" },
    server = "yamlls",
    files = {
      ["pipeline.yaml"] = [[
title: defaults
defaults: &defaults
  image: alpine
build:
  <<: *defaults
  script: make
]],
    },
    cases = {
      {
        kind = "anchor",
        file = "pipeline.yaml",
        at = "<<: *«defaults»",
        -- The server answers with the first line below the anchor.
        to = {
          { file = "pipeline.yaml", text = "&defaults" },
          { file = "pipeline.yaml", text = "image: alpine" },
        },
      },
    },
  },
  {
    name = "json",
    needs = { "vscode-json-language-server" },
    open = "package.json",
    without_definitions = { "jsonls" },
    files = { ["package.json"] = '{ "name": "shop" }\n' },
  },
  {
    name = "biome",
    needs = { "biome" },
    open = "package.json",
    without_definitions = { "biome" },
    files = {
      -- It starts only where a project has settings for it.
      ["biome.json"] = "{}\n",
      ["package.json"] = '{ "name": "shop" }\n',
    },
  },
  {
    name = "ruff",
    needs = { "ruff" },
    open = "main.py",
    without_definitions = { "ruff" },
    files = { ["main.py"] = "print(1)\n" },
  },
  {
    name = "toml",
    needs = { "taplo" },
    open = "settings.toml",
    without_definitions = { "taplo" },
    files = { ["settings.toml"] = "[shop]\nopen = true\n" },
  },
  {
    name = "html",
    needs = { "superhtml" },
    open = "index.html",
    without_definitions = { "superhtml" },
    files = {
      ["index.html"] = '<!doctype html>\n<html lang="en"><head><title>Shop</title></head></html>\n',
    },
  },
  {
    name = "go",
    needs = { "gopls", "go" },
    server = "gopls",
    files = {
      ["go.mod"] = "module example.test/shop\n\ngo 1.21\n",
      ["prices/prices.go"] = [[
package prices

// WithTax adds the tax.
func WithTax(amount int) int {
	return amount + 7
}
]],
      ["main.go"] = [[
package main

import (
	"fmt"

	"example.test/shop/prices"
)

func local() int {
	return 1
}

func main() {
	fmt.Println(prices.WithTax(local()))
}
]],
    },
    cases = {
      {
        kind = "same file",
        file = "main.go",
        at = "WithTax(«local»())",
        to = { { file = "main.go", text = "func local" } },
      },
      {
        kind = "other package",
        file = "main.go",
        at = "prices.«WithTax»(",
        to = { { file = "prices/prices.go", text = "func WithTax" } },
      },
      {
        kind = "standard library",
        file = "main.go",
        at = "fmt.«Println»(",
        to = { { file = "*/fmt/print.go", text = "func Println" } },
      },
    },
  },
  {
    name = "typescript",
    needs = { "vtsls" },
    server = "vtsls",
    files = {
      ["package.json"] = '{ "name": "shop" }\n',
      ["prices.ts"] = [[
export function withTax(amount: number): number {
  return amount + 7;
}
]],
      ["main.ts"] = [[
import { withTax } from "./prices";

function local(): number {
  return 1;
}

console.log(withTax(local()));
console.log("shop".toUpperCase());
]],
    },
    cases = {
      {
        kind = "same file",
        file = "main.ts",
        at = "withTax(«local»())",
        to = { { file = "main.ts", text = "function local" } },
      },
      {
        kind = "other file",
        file = "main.ts",
        at = "console.log(«withTax»(",
        to = { { file = "prices.ts", text = "function withTax" } },
      },
      {
        kind = "standard library",
        file = "main.ts",
        at = '"shop".«toUpperCase»()',
        to = { { file = "*/lib.es5.d.ts", text = "toUpperCase" } },
      },
    },
  },
  {
    name = "javascript",
    needs = { "vtsls" },
    server = "vtsls",
    files = {
      ["package.json"] = '{ "name": "shop", "type": "module" }\n',
      ["prices.js"] = "export function withTax(amount) {\n  return amount + 7;\n}\n",
      ["main.js"] = 'import { withTax } from "./prices.js";\n\nconsole.log(withTax(1));\n',
    },
    cases = {
      {
        kind = "other file",
        file = "main.js",
        at = "console.log(«withTax»(",
        to = { { file = "prices.js", text = "function withTax" } },
      },
    },
  },
  {
    name = "thrift",
    needs = { "thriftls" },
    server = "thriftls",
    files = {
      ["prices.thrift"] = [[
struct Price {
  1: i32 amount;
}
]],
      ["shop.thrift"] = [[
include "prices.thrift"

struct Item {
  1: string name;
}

struct Order {
  1: Item item;
  2: prices.Price price;
}
]],
    },
    cases = {
      {
        kind = "same file",
        file = "shop.thrift",
        at = "1: «Item» item",
        to = { { file = "shop.thrift", text = "struct Item" } },
      },
      {
        kind = "other file",
        file = "shop.thrift",
        at = "2: prices.«Price» price",
        to = { { file = "prices.thrift", text = "struct Price" } },
      },
    },
  },
  {
    name = "dockerfile",
    needs = { "docker-langserver" },
    server = "dockerls",
    files = {
      ["Dockerfile"] = [[
ARG FOLDER=/builder
FROM alpine:3 AS builder
RUN echo builder >/made

FROM alpine:3
COPY --from=builder /made /made
]],
    },
    cases = {
      {
        kind = "stage",
        file = "Dockerfile",
        at = "--from=«builder»",
        to = { { file = "Dockerfile", text = "AS builder" } },
      },
    },
  },
}
