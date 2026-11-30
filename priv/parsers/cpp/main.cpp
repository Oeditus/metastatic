// vim:ts=2:sw=2:et
//─────────────────────────────────────────────────────────────────────────────
// metastatic-cpp-parser — C++ AST bridge for Metastatic.
//
// Uses libclang to parse C++ source into a JSON AST (M1) and to reconstruct
// source from that AST. Follows the standard Metastatic bridge protocol:
//
//   metastatic-cpp-parser parse   <file.cpp>  -> {"ok":true,"ast":{...}}
//   metastatic-cpp-parser unparse <file.json> -> {"ok":true,"source":"..."}
//   metastatic-cpp-parser fmt     <file.cpp>  -> {"ok":true,"source":"..."}
//   metastatic-cpp-parser selftest [ignored]  -> {"ok":true,"ast":{...}}
//
// Exit status is always 0 for a *reported* failure; non-zero only for bridge
// usage errors. The Elixir side treats non-zero exit as an error.
//─────────────────────────────────────────────────────────────────────────────
// Copyright (c) 2026, Serge Aleynikov
//─────────────────────────────────────────────────────────────────────────────
#include <clang-c/Index.h>
#include <charconv>
#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <dirent.h>
#include <cstring>
#include <fstream>
#include <functional>
#include <iostream>
#include <string>
#include <string_view>
#include <atomic>
#include <mutex>
#include <set>
#include <shared_mutex>
#include <unordered_map>
#include <sys/stat.h>
#include <thread>
#include <unistd.h>
#include <vector>

// This variable in the Makefile defines the highest supported C++ standard
#ifndef METASTATIC_CXX_STD
#define METASTATIC_CXX_STD "-std=c++17"
#endif

//─── Numeric formatting helpers ─────────────────────────────────────────────

static void append_uint(std::string& out, unsigned val) {
  char buf[16];
  auto [ptr, ec] = std::to_chars(buf, buf + sizeof(buf), val);
  out.append(buf, ptr);
}

static void append_llong(std::string& out, long long val) {
  char buf[24];
  auto [ptr, ec] = std::to_chars(buf, buf + sizeof(buf), val);
  out.append(buf, ptr);
}

static void append_double(std::string& out, double val) {
  char buf[32];
  auto [ptr, ec] = std::to_chars(buf, buf + sizeof(buf), val);
  out.append(buf, ptr);
}

//─── JSON helpers (minimal, no external dependency) ──────────────────────────

static void json_escape(std::string& out, std::string_view s) {
  out.reserve(out.size() + s.size() + 8);
  for (char c : s) {
    switch (c) {
      case '"':  out += "\\\""; break;
      case '\\': out += "\\\\"; break;
      case '\n': out += "\\n";  break;
      case '\r': out += "\\r";  break;
      case '\t': out += "\\t";  break;
      case '\b': out += "\\b";  break;
      case '\f': out += "\\f";  break;
      default:
        if (static_cast<unsigned char>(c) < 0x20) {
          char buf[8];
          std::snprintf(buf, sizeof(buf), "\\u%04x", static_cast<unsigned char>(c));
          out += buf;
        } else {
          out += c;
        }
    }
  }
}

static void json_string(std::string& out, std::string_view s) {
  out += '"';
  json_escape(out, s);
  out += '"';
}

//─── CXString RAII helper ────────────────────────────────────────────────────

static std::string to_string(CXString cx) {
  const char* cstr = clang_getCString(cx);
  std::string s    = cstr ? cstr : "";
  clang_disposeString(cx);
  return s;
}

//─── Read file contents ──────────────────────────────────────────────────────

static std::string read_file(const char* path) {
  std::ifstream f(path, std::ios::binary | std::ios::ate);
  if (!f) return "";
  auto size = f.tellg();
  if (size <= 0) return "";
  f.seekg(0);
  std::string content(static_cast<size_t>(size), '\0');
  f.read(content.data(), size);
  return content;
}

//─── Span ────────────────────────────────────────────────────────────────────

struct Span {
  unsigned line = 0, col = 0, end_line = 0, end_col = 0;

  void to_json(std::string& out) const {
    out += "{\"line\":";     append_uint(out, line);
    out += ",\"col\":";      append_uint(out, col);
    out += ",\"end_line\":"; append_uint(out, end_line);
    out += ",\"end_col\":";  append_uint(out, end_col);
    out += '}';
  }
};

static Span cursor_span(CXCursor cursor) {
  Span             span;
  CXSourceRange    range = clang_getCursorExtent(cursor);
  CXSourceLocation start = clang_getRangeStart(range);
  CXSourceLocation end   = clang_getRangeEnd(range);
  unsigned sl, sc, el, ec;
  clang_getSpellingLocation(start, nullptr, &sl, &sc, nullptr);
  clang_getSpellingLocation(end,   nullptr, &el, &ec, nullptr);
  span.line     = sl;  span.col     = sc;
  span.end_line = el;  span.end_col = ec;
  return span;
}

//─── Cursor kind → string mapping ────────────────────────────────────────────

static const char* kind_name(CXCursorKind kind) {
  switch (kind) {
    // Declarations
    case CXCursor_TranslationUnit:          return "File";
    case CXCursor_FunctionDecl:             return "FunctionDef";
    case CXCursor_FunctionTemplate:         return "FunctionDef";
    case CXCursor_CXXMethod:                return "FunctionDef";
    case CXCursor_Constructor:              return "FunctionDef";
    case CXCursor_Destructor:               return "FunctionDef";
    case CXCursor_ParmDecl:                 return "Param";
    case CXCursor_VarDecl:                  return "VarDecl";
    case CXCursor_FieldDecl:                return "FieldDecl";
    case CXCursor_ClassDecl:                return "ClassDef";
    case CXCursor_StructDecl:               return "StructDef";
    case CXCursor_EnumDecl:                 return "EnumDef";
    case CXCursor_EnumConstantDecl:         return "EnumConstant";
    case CXCursor_Namespace:                return "NamespaceDef";
    case CXCursor_ClassTemplate:            return "ClassTemplateDef";
    case CXCursor_TemplateTypeParameter:    return "TemplateTypeParam";
    case CXCursor_NonTypeTemplateParameter: return "NonTypeTemplateParam";
    case CXCursor_UsingDeclaration:         return "UsingDecl";
    case CXCursor_UsingDirective:           return "UsingDirective";
    case CXCursor_TypeAliasDecl:            return "TypeAlias";
    case CXCursor_TypedefDecl:              return "TypedefDecl";
    case CXCursor_CXXAccessSpecifier:       return "AccessSpec";
    case CXCursor_CXXBaseSpecifier:         return "BaseSpec";
    case CXCursor_InclusionDirective:       return "IncludeDirective";
    case CXCursor_UnionDecl:                return "UnionDef";
    case CXCursor_FriendDecl:               return "FriendDecl";
    case CXCursor_LinkageSpec:              return "LinkageSpec";
    case CXCursor_ConversionFunction:       return "FunctionDef";
    case CXCursor_StaticAssert:             return "StaticAssert";
    case CXCursor_TypeAliasTemplateDecl:    return "TypeAliasTemplate";
    case CXCursor_ClassTemplatePartialSpecialization: return "ClassTemplateDef";
    case CXCursor_ConceptDecl:              return "ConceptDecl";
    case CXCursor_UnexposedDecl:            return "UnexposedDecl";
    case CXCursor_TemplateTemplateParameter: return "TemplateTemplateParam";

    // Expressions
    case CXCursor_IntegerLiteral:           return "IntLiteral";
    case CXCursor_FloatingLiteral:          return "FloatLiteral";
    case CXCursor_CharacterLiteral:         return "CharLiteral";
    case CXCursor_StringLiteral:            return "StringLiteral";
    case CXCursor_CXXBoolLiteralExpr:       return "BoolLiteral";
    case CXCursor_CXXNullPtrLiteralExpr:    return "NullLiteral";
    case CXCursor_DeclRefExpr:              return "Identifier";
    case CXCursor_MemberRefExpr:            return "MemberExpr";
    case CXCursor_CallExpr:                 return "CallExpr";
    case CXCursor_BinaryOperator:           return "BinaryExpr";
    case CXCursor_UnaryOperator:            return "UnaryExpr";
    case CXCursor_CompoundAssignOperator:   return "CompoundAssignment";
    case CXCursor_ConditionalOperator:      return "TernaryExpr";
    case CXCursor_ArraySubscriptExpr:       return "SubscriptExpr";
    case CXCursor_ParenExpr:                return "ParenExpr";
    case CXCursor_CStyleCastExpr:           return "CastExpr";
    case CXCursor_CXXStaticCastExpr:        return "StaticCastExpr";
    case CXCursor_CXXDynamicCastExpr:       return "DynamicCastExpr";
    case CXCursor_CXXReinterpretCastExpr:   return "ReinterpretCastExpr";
    case CXCursor_CXXConstCastExpr:         return "ConstCastExpr";
    case CXCursor_CXXFunctionalCastExpr:    return "FunctionalCastExpr";
    case CXCursor_CXXNewExpr:               return "NewExpr";
    case CXCursor_CXXDeleteExpr:            return "DeleteExpr";
    case CXCursor_CXXThrowExpr:             return "ThrowExpr";
    case CXCursor_CXXThisExpr:              return "ThisExpr";
    case CXCursor_LambdaExpr:               return "LambdaExpr";
    case CXCursor_UnexposedExpr:            return "UnexposedExpr";
    case CXCursor_InitListExpr:             return "InitListExpr";
    case CXCursor_UnaryExpr:                return "SizeofExpr";
    case CXCursor_PackExpansionExpr:        return "PackExpansionExpr";
    case CXCursor_RequiresExpr:             return "RequiresExpr";
    case CXCursor_MemberRef:                return "MemberRef";
    case CXCursor_OverloadedDeclRef:        return "OverloadedDeclRef";

    // Statements
    case CXCursor_CompoundStmt:             return "Block";
    case CXCursor_ReturnStmt:               return "ReturnStmt";
    case CXCursor_DeclStmt:                 return "DeclStmt";
    case CXCursor_IfStmt:                   return "IfStmt";
    case CXCursor_WhileStmt:                return "WhileStmt";
    case CXCursor_ForStmt:                  return "ForStmt";
    case CXCursor_CXXForRangeStmt:          return "ForRangeStmt";
    case CXCursor_DoStmt:                   return "DoStmt";
    case CXCursor_SwitchStmt:               return "SwitchStmt";
    case CXCursor_CaseStmt:                 return "CaseStmt";
    case CXCursor_DefaultStmt:              return "DefaultStmt";
    case CXCursor_BreakStmt:                return "BreakStmt";
    case CXCursor_ContinueStmt:             return "ContinueStmt";
    case CXCursor_CXXTryStmt:               return "TryStmt";
    case CXCursor_CXXCatchStmt:             return "CatchClause";
    case CXCursor_NullStmt:                 return "EmptyStmt";
    case CXCursor_GotoStmt:                 return "GotoStmt";
    case CXCursor_LabelStmt:                return "LabelStmt";
    case CXCursor_GCCAsmStmt:               return "AsmStmt";

    // Types
    case CXCursor_TypeRef:                  return "TypeRef";
    case CXCursor_TemplateRef:              return "TemplateRef";
    case CXCursor_NamespaceRef:             return "NamespaceRef";

    // Preprocessor
    case CXCursor_MacroExpansion:           return "MacroExpansion";
    case CXCursor_MacroDefinition:          return "MacroDefinition";

    // Attributes
    case CXCursor_UnexposedAttr:            return "Attribute";
    case CXCursor_CXXFinalAttr:             return "Attribute";
    case CXCursor_CXXOverrideAttr:          return "Attribute";
    case CXCursor_WarnUnusedAttr:           return "Attribute";
    case CXCursor_WarnUnusedResultAttr:     return "Attribute";
    case CXCursor_VisibilityAttr:           return "Attribute";
    case CXCursor_PureAttr:                 return "Attribute";
    case CXCursor_ConstAttr:                return "Attribute";

    default:                                return "Unsupported";
  }
}

//─── AST → JSON conversion ───────────────────────────────────────────────────

static std::string cursor_spelling(CXCursor cursor) {
  return to_string(clang_getCursorSpelling(cursor));
}

static std::string cursor_type_spelling(CXCursor cursor) {
  CXType type = clang_getCursorType(cursor);
  return to_string(clang_getTypeSpelling(type));
}

static std::string cursor_result_type_spelling(CXCursor cursor) {
  CXType rtype = clang_getCursorResultType(cursor);
  if (rtype.kind == CXType_Invalid) return "";
  return to_string(clang_getTypeSpelling(rtype));
}

static std::string cursor_source_text(CXCursor cursor, CXTranslationUnit tu) {
  CXSourceRange range    = clang_getCursorExtent(cursor);
  CXToken*      tokens   = nullptr;
  unsigned      n_tokens = 0;
  clang_tokenize(tu, range, &tokens, &n_tokens);

  std::string result;
  for (unsigned i = 0; i < n_tokens; i++) {
    if (i > 0) result += ' ';
    result += to_string(clang_getTokenSpelling(tu, tokens[i]));
  }
  clang_disposeTokens(tu, tokens, n_tokens);
  return result;
}

static std::string get_operator_token(CXCursor cursor, CXTranslationUnit tu) {
  CXCursorKind  kind  = clang_getCursorKind(cursor);
  CXSourceRange range = clang_getCursorExtent(cursor);

  if (kind == CXCursor_BinaryOperator || kind == CXCursor_CompoundAssignOperator) {
    struct ChildVisitorData {
      CXSourceLocation first_child_end;
      bool             found;
    } data{};

    clang_visitChildren(cursor,
      [](CXCursor child, CXCursor /*parent*/, CXClientData client_data) -> CXChildVisitResult {
        auto *d = static_cast<ChildVisitorData*>(client_data);
        if (!d->found) {
          d->first_child_end = clang_getRangeEnd(clang_getCursorExtent(child));
          d->found           = true;
        }
        return CXChildVisit_Break;
      }, &data);

    if (data.found) {
      unsigned child_end_offset = 0;
      clang_getSpellingLocation(data.first_child_end, nullptr, nullptr, nullptr, &child_end_offset);

      CXToken* tokens   = nullptr;
      unsigned n_tokens = 0;
      clang_tokenize(tu, range, &tokens, &n_tokens);

      for (unsigned i = 0; i < n_tokens; i++) {
        unsigned offset = 0;
        clang_getSpellingLocation(clang_getTokenLocation(tu, tokens[i]),
                                  nullptr, nullptr, nullptr, &offset);
        if (offset >= child_end_offset) {
          CXTokenKind tkind = clang_getTokenKind(tokens[i]);
          if (tkind == CXToken_Punctuation || tkind == CXToken_Keyword) {
            std::string tok = to_string(clang_getTokenSpelling(tu, tokens[i]));
            clang_disposeTokens(tu, tokens, n_tokens);
            return tok;
          }
        }
      }
      clang_disposeTokens(tu, tokens, n_tokens);
    }
  }

  if (kind == CXCursor_UnaryOperator) {
    CXToken* tokens   = nullptr;
    unsigned n_tokens = 0;
    clang_tokenize(tu, range, &tokens, &n_tokens);
    std::string result;
    if (n_tokens > 0) {
      if (clang_getTokenKind(tokens[0]) == CXToken_Punctuation)
        result = to_string(clang_getTokenSpelling(tu, tokens[0]));
      else if (clang_getTokenKind(tokens[n_tokens - 1]) == CXToken_Punctuation)
        result = to_string(clang_getTokenSpelling(tu, tokens[n_tokens - 1]));
    }
    clang_disposeTokens(tu, tokens, n_tokens);
    return result;
  }

  return "";
}

// Forward declaration
static void cursor_to_json(std::string& out, CXCursor cursor, CXTranslationUnit tu, int depth);

struct VisitorState {
  CXTranslationUnit tu;
  std::string&      out;
  int               depth;
  CXFile            main_file;
  bool              first;
};

static bool cursor_is_in_main_file(CXCursor cursor, CXFile main_file) {
  if (!main_file) return true;
  CXSourceLocation loc  = clang_getCursorLocation(cursor);
  CXFile           file = nullptr;
  clang_getSpellingLocation(loc, &file, nullptr, nullptr, nullptr);
  return clang_File_isEqual(file, main_file);
}

static CXChildVisitResult visit_child(CXCursor cursor, CXCursor /*parent*/, CXClientData client_data) {
  auto *state = static_cast<VisitorState*>(client_data);
  if (state->main_file && !cursor_is_in_main_file(cursor, state->main_file))
    return CXChildVisit_Continue;
  if (!state->first) state->out += ',';
  state->first = false;
  cursor_to_json(state->out, cursor, state->tu, state->depth + 1);
  return CXChildVisit_Continue;
}

static bool children_json(std::string& out, CXCursor cursor, CXTranslationUnit tu, int depth, CXFile main_file = nullptr) {
  out += '[';
  VisitorState state{tu, out, depth, main_file, true};
  clang_visitChildren(cursor, visit_child, &state);
  out += ']';
  return !state.first;
}

static void get_literal_value_json(std::string& out, CXCursor cursor, CXTranslationUnit tu, const char* kind) {
  using namespace std::string_view_literals;

  if ("IntLiteral"sv == kind) {
    std::string text  = cursor_source_text(cursor, tu);
    std::string clean = text;
    while (!clean.empty() && (clean.back() == 'u' || clean.back() == 'U' ||
           clean.back() == 'l' || clean.back() == 'L')) {
      clean.pop_back();
    }
    try {
      long long val = 0;
      if      (clean.size() > 2 && clean[0] == '0' && (clean[1] == 'x' || clean[1] == 'X'))
        val = std::stoll(clean, nullptr, 16);
      else if (clean.size() > 2 && clean[0] == '0' && (clean[1] == 'b' || clean[1] == 'B'))
        val = std::stoll(clean.substr(2), nullptr, 2);
      else if (clean.size() > 1 && clean[0] == '0')
        val = std::stoll(clean, nullptr, 8);
      else
        val = std::stoll(clean);
      out += ",\"value\":";     append_llong(out, val);
      out += ",\"value_type\":\"int\",\"text\":"; json_string(out, text);
    } catch (...) {
      out += ",\"value\":0,\"value_type\":\"int\",\"text\":"; json_string(out, text);
    }
    return;
  }

  if ("FloatLiteral"sv == kind) {
    std::string text  = cursor_source_text(cursor, tu);
    std::string clean = text;
    while (!clean.empty() && (clean.back() == 'f' || clean.back() == 'F' ||
           clean.back() == 'l' || clean.back() == 'L')) {
      clean.pop_back();
    }
    try {
      double val = std::stod(clean);
      out += ",\"value\":";     append_double(out, val);
      out += ",\"value_type\":\"float\",\"text\":"; json_string(out, text);
    } catch (...) {
      out += ",\"value\":0.0,\"value_type\":\"float\",\"text\":"; json_string(out, text);
    }
    return;
  }

  if ("StringLiteral"sv == kind) {
    std::string text = cursor_source_text(cursor, tu);
    if (text.size() >= 2 && text.front() == '"' && text.back() == '"')
      text = text.substr(1, text.size() - 2);
    out += ",\"value\":"; json_string(out, text);
    return;
  }

  if ("CharLiteral"sv == kind) {
    std::string text = cursor_source_text(cursor, tu);
    if (text.size() >= 2 && text.front() == '\'' && text.back() == '\'')
      text = text.substr(1, text.size() - 2);
    out += ",\"value\":"; json_string(out, text);
    return;
  }

  if ("BoolLiteral"sv == kind) {
    std::string text = cursor_source_text(cursor, tu);
    out += ",\"value\":";
    out += (text == "true") ? "true" : "false";
    return;
  }
}

static void cursor_to_json(std::string& out, CXCursor cursor, CXTranslationUnit tu, int depth) {
  if (depth > 200) {
    out += "{\"kind\":\"Unsupported\",\"text\":\"<max depth exceeded>\","
           "\"span\":{\"line\":0,\"col\":0,\"end_line\":0,\"end_col\":0}}";
    return;
  }

  CXCursorKind ck   = clang_getCursorKind(cursor);
  const char*  kind = kind_name(ck);
  Span         span = cursor_span(cursor);
  std::string  name = cursor_spelling(cursor);

  out += "{\"kind\":"; json_string(out, kind);
  out += ",\"span\":"; span.to_json(out);

  if (!name.empty()) {
    out += ",\"name\":"; json_string(out, name);
  }

  //─── Kind-specific fields ──────────────────────────────────────────────
  using namespace std::string_view_literals;

  if ("FunctionDef"sv == kind) {
    std::string ret_type = cursor_result_type_spelling(cursor);
    if (!ret_type.empty()) {
      out += ",\"type_node\":{\"kind\":\"TypeName\",\"name\":";
      json_string(out, ret_type);
      out += '}';
    }

    bool is_constructor = (ck == CXCursor_Constructor);
    bool is_destructor  = (ck == CXCursor_Destructor);
    bool is_method      = (ck == CXCursor_CXXMethod);
    bool is_template    = (ck == CXCursor_FunctionTemplate);
    bool is_conversion  = (ck == CXCursor_ConversionFunction);
    if (is_constructor) out += ",\"constructor\":true";
    if (is_destructor)  out += ",\"destructor\":true";
    if (is_method)      out += ",\"method\":true";
    if (is_template)    out += ",\"template\":true";
    if (is_conversion)  out += ",\"conversion\":true,\"method\":true";

    if (clang_CXXMethod_isVirtual(cursor))     out += ",\"virtual\":true";
    if (clang_CXXMethod_isStatic(cursor))      out += ",\"static\":true";
    if (clang_CXXMethod_isConst(cursor))       out += ",\"const\":true";
    if (clang_CXXMethod_isPureVirtual(cursor)) out += ",\"pure_virtual\":true";
  }

  if ("Param"sv == kind || "VarDecl"sv == kind || "FieldDecl"sv == kind) {
    std::string type_name = cursor_type_spelling(cursor);
    if (!type_name.empty()) {
      out += ",\"type_node\":{\"kind\":\"TypeName\",\"name\":";
      json_string(out, type_name);
      out += '}';
    }
    CXType type = clang_getCursorType(cursor);
    if (clang_isConstQualifiedType(type))
      out += ",\"const\":true";
  }

  if ("BinaryExpr"sv == kind || "CompoundAssignment"sv == kind || "UnaryExpr"sv == kind) {
    std::string op = get_operator_token(cursor, tu);
    if (!op.empty()) {
      out += ",\"op\":"; json_string(out, op);
    }
  }

  if ("MemberExpr"sv == kind) {
    std::string text = cursor_source_text(cursor, tu);
    if (text.find("->") != std::string::npos)
      out += ",\"arrow\":true";
  }

  if ("IncludeDirective"sv == kind) {
    CXFile included = clang_getIncludedFile(cursor);
    if (included) {
      std::string path = to_string(clang_getFileName(included));
      out += ",\"path\":"; json_string(out, path);
    }
    std::string text = cursor_source_text(cursor, tu);
    out += ",\"system\":";
    out += (text.find('<') != std::string::npos) ? "true" : "false";
  }

  if ("ClassDef"sv == kind || "StructDef"sv == kind) {
    if (ck == CXCursor_ClassTemplate)
      out += ",\"template\":true";
  }

  if ("ClassTemplateDef"sv == kind && ck == CXCursor_ClassTemplatePartialSpecialization) {
    out += ",\"partial_specialization\":true";
    std::string text = cursor_source_text(cursor, tu);
    out += ",\"text\":"; json_string(out, text);
  }

  if ("EnumDef"sv == kind) {
    if (clang_EnumDecl_isScoped(cursor))
      out += ",\"scoped\":true";
    CXType underlying = clang_getEnumDeclIntegerType(cursor);
    if (underlying.kind != CXType_Invalid) {
      std::string utype = to_string(clang_getTypeSpelling(underlying));
      if (!utype.empty() && utype != "unsigned int" && utype != "int") {
        out += ",\"underlying_type\":"; json_string(out, utype);
      }
    }
  }

  if ("EnumConstant"sv == kind) {
    long long val = clang_getEnumConstantDeclValue(cursor);
    out += ",\"value\":"; append_llong(out, val);
  }

  if ("AccessSpec"sv == kind) {
    CX_CXXAccessSpecifier access = clang_getCXXAccessSpecifier(cursor);
    switch (access) {
      case CX_CXXPublic:    out += ",\"access\":\"public\"";    break;
      case CX_CXXProtected: out += ",\"access\":\"protected\""; break;
      case CX_CXXPrivate:   out += ",\"access\":\"private\"";   break;
      default: break;
    }
  }

  if ("BaseSpec"sv == kind) {
    CX_CXXAccessSpecifier access = clang_getCXXAccessSpecifier(cursor);
    switch (access) {
      case CX_CXXPublic:    out += ",\"access\":\"public\"";    break;
      case CX_CXXProtected: out += ",\"access\":\"protected\""; break;
      case CX_CXXPrivate:   out += ",\"access\":\"private\"";   break;
      default: break;
    }
    out += ",\"virtual\":";
    out += clang_isVirtualBase(cursor) ? "true" : "false";
  }

  get_literal_value_json(out, cursor, tu, kind);

  if ("StaticAssert"sv == kind || "ConceptDecl"sv == kind || "RequiresExpr"sv == kind ||
      "AsmStmt"sv == kind || "LinkageSpec"sv == kind || "TypeAliasTemplate"sv == kind ||
      "PackExpansionExpr"sv == kind || "SizeofExpr"sv == kind || "UnexposedDecl"sv == kind ||
      "MacroExpansion"sv == kind || "MacroDefinition"sv == kind) {
    std::string text = cursor_source_text(cursor, tu);
    out += ",\"text\":"; json_string(out, text);
  }

  if ("FriendDecl"sv == kind) {
    std::string text = cursor_source_text(cursor, tu);
    out += ",\"text\":"; json_string(out, text);
  }

  if ("Attribute"sv == kind) {
    std::string text = cursor_source_text(cursor, tu);
    out += ",\"text\":"; json_string(out, text);
  }

  if ("MemberRef"sv == kind || "OverloadedDeclRef"sv == kind) {
    std::string text = cursor_source_text(cursor, tu);
    if (!text.empty()) {
      out += ",\"text\":"; json_string(out, text);
    }
  }

  if ("UnionDef"sv == kind) {
    // unions are structurally like structs
  }

  if ("Unsupported"sv == kind) {
    std::string text = cursor_source_text(cursor, tu);
    std::string native_kind_str = to_string(clang_getCursorKindSpelling(ck));
    out += ",\"native_kind\":"; json_string(out, native_kind_str);
    out += ",\"text\":";        json_string(out, text);

    if (native_kind_str == "VariableRef") {
      CXSourceLocation loc = clang_getCursorLocation(cursor);
      unsigned offset = 0;
      CXFile file = nullptr;
      clang_getSpellingLocation(loc, &file, nullptr, nullptr, &offset);
      if (file && offset > 0) {
        CXSourceLocation prev = clang_getLocationForOffset(tu, file, offset - 1);
        CXSourceRange prev_range = clang_getRange(prev, loc);
        CXToken* prev_tokens = nullptr;
        unsigned n_prev = 0;
        clang_tokenize(tu, prev_range, &prev_tokens, &n_prev);
        if (n_prev > 0) {
          std::string prev_tok = to_string(clang_getTokenSpelling(tu, prev_tokens[0]));
          if (prev_tok == "&") out += ",\"by_ref\":true";
        }
        if (prev_tokens) clang_disposeTokens(tu, prev_tokens, n_prev);
      }
    }
  }

  if ("UnexposedExpr"sv == kind) {
    std::string text = cursor_source_text(cursor, tu);
    out += ",\"text\":"; json_string(out, text);
  }

  {
    size_t mark = out.size();
    out += ",\"children\":";
    bool has = children_json(out, cursor, tu, depth);
    if (!has) out.resize(mark);
  }

  out += '}';
}

//─── JSON → Source (unparse) ─────────────────────────────────────────────────

struct JsonValue;

struct JsonObject {
  std::vector<std::string>   keys;
  std::vector<JsonValue>     vals;
  const JsonValue* get(std::string_view key) const;
};

struct JsonArray {
  std::vector<JsonValue> items;
};

struct JsonValue {
  enum Type { Null, Bool, Number, String, Array, Object } type = Null;
  bool        bool_val = false;
  double      num_val  = 0;
  std::string str_val;
  JsonArray   arr_val;
  JsonObject  obj_val;

  std::string_view      as_string() const { return type == String ? std::string_view(str_val) : std::string_view(); }
  double                as_number() const { return type == Number ? num_val : 0;      }
  bool                  as_bool()   const { return type == Bool   ? bool_val : false; }
  bool                  is_null()   const { return type == Null;                      }
  const JsonObject&     as_object() const { return obj_val;                           }
  const JsonArray&      as_array()  const { return arr_val;                           }
};

const JsonValue* JsonObject::get(std::string_view key) const {
  for (size_t i = 0; i < keys.size(); i++)
    if (keys[i] == key) return &vals[i];

  return nullptr;
}

static void skip_ws(const std::string& s, size_t& i) {
  while (i < s.size() && (s[i] == ' ' || s[i] == '\n' || s[i] == '\r' || s[i] == '\t')) i++;
}

static JsonValue parse_json(const std::string& s, size_t& i);

static std::string parse_json_string(const std::string& s, size_t& i) {
  if (i >= s.size() || s[i] != '"') return "";
  i++;
  std::string out;
  while (i < s.size() && s[i] != '"') {
    if (s[i] == '\\' && i + 1 < s.size()) {
      i++;
      switch (s[i]) {
        case '"':  out += '"';  break;
        case '\\': out += '\\'; break;
        case 'n':  out += '\n'; break;
        case 'r':  out += '\r'; break;
        case 't':  out += '\t'; break;
        case '/':  out += '/';  break;
        default:   out += '\\'; out += s[i]; break;
      }
    } else {
      out += s[i];
    }
    i++;
  }
  if (i < s.size()) i++;
  return out;
}

static JsonValue parse_json(const std::string& s, size_t& i) {
  skip_ws(s, i);
  JsonValue v;
  if (i >= s.size()) return v;

  if (s[i] == '"') {
    v.type    = JsonValue::String;
    v.str_val = parse_json_string(s, i);
  } else if (s[i] == '{') {
    v.type = JsonValue::Object;
    i++;
    skip_ws(s, i);
    while (i < s.size() && s[i] != '}') {
      skip_ws(s, i);
      std::string key = parse_json_string(s, i);
      skip_ws(s, i);
      if (i < s.size() && s[i] == ':') i++;
      JsonValue val = parse_json(s, i);
      v.obj_val.keys.push_back(std::move(key));
      v.obj_val.vals.push_back(std::move(val));
      skip_ws(s, i);
      if (i < s.size() && s[i] == ',') i++;
    }
    if (i < s.size()) i++;
  } else if (s[i] == '[') {
    v.type = JsonValue::Array;
    i++;
    skip_ws(s, i);
    while (i < s.size() && s[i] != ']') {
      v.arr_val.items.push_back(parse_json(s, i));
      skip_ws(s, i);
      if (i < s.size() && s[i] == ',') i++;
    }
    if (i < s.size()) i++;
  } else if (s[i] == 't') {
    v.type = JsonValue::Bool; v.bool_val = true;
    i += 4;
  } else if (s[i] == 'f') {
    v.type = JsonValue::Bool; v.bool_val = false;
    i += 5;
  } else if (s[i] == 'n') {
    v.type = JsonValue::Null;
    i += 4;
  } else {
    v.type = JsonValue::Number;
    size_t start = i;
    if (s[i] == '-') i++;
    while (i < s.size() && (s[i] >= '0' && s[i] <= '9')) i++;
    if (i < s.size() && s[i] == '.') {
      i++;
      while (i < s.size() && s[i] >= '0' && s[i] <= '9') i++;
    }
    if (i < s.size() && (s[i] == 'e' || s[i] == 'E')) {
      i++;
      if (i < s.size() && (s[i] == '+' || s[i] == '-')) i++;
      while (i < s.size() && s[i] >= '0' && s[i] <= '9') i++;
    }
    v.num_val = std::stod(s.substr(start, i - start));
  }
  return v;
}

static void node_to_source(std::string& out, const JsonValue& node, int indent);

static void append_indent(std::string& out, int level) {
  out.append(static_cast<size_t>(level) * 4, ' ');
}

static void children_to_source(std::string& out, const JsonValue &node, int indent, std::string_view sep = "\n") {
  const JsonValue* children = node.as_object().get("children");
  if (!children || children->type != JsonValue::Array) return;
  for (size_t i = 0; i < children->arr_val.items.size(); i++) {
    if      (i > 0 && sep == "\n") out += '\n';
    else if (i > 0)                out += sep;
    node_to_source(out, children->arr_val.items[i], indent);
  }
}

static void node_to_source(std::string& out, const JsonValue& node, int indent) {
  if (node.type != JsonValue::Object) return;
  const JsonValue* kind_v = node.as_object().get("kind");
  if (!kind_v) return;
  std::string_view kind   = kind_v->as_string();
  const JsonValue* name_v = node.as_object().get("name");
  std::string_view name   = name_v ? name_v->as_string() : std::string_view();

  //─── Literals ────────────────────────────────────────────────────────────

  if (kind == "File") {
    children_to_source(out, node, indent, "\n\n");
    return;
  }

  if (kind == "IntLiteral") {
    const JsonValue* text_v = node.as_object().get("text");
    if (text_v) { out += text_v->as_string(); return; }
    const JsonValue* val_v = node.as_object().get("value");
    if (val_v) { append_llong(out, static_cast<long long>(val_v->as_number())); return; }
    out += '0';
    return;
  }

  if (kind == "FloatLiteral") {
    const JsonValue* text_v = node.as_object().get("text");
    if (text_v) { out += text_v->as_string(); return; }
    const JsonValue* val_v = node.as_object().get("value");
    if (val_v) { append_double(out, val_v->as_number()); return; }
    out += "0.0";
    return;
  }

  if (kind == "StringLiteral") {
    const JsonValue* val_v = node.as_object().get("value");
    out += '"';
    if (val_v) json_escape(out, val_v->as_string());
    out += '"';
    return;
  }

  if (kind == "CharLiteral") {
    const JsonValue* val_v = node.as_object().get("value");
    out += '\'';
    if (val_v) out += val_v->as_string();
    out += '\'';
    return;
  }

  if (kind == "BoolLiteral") {
    const JsonValue* val_v = node.as_object().get("value");
    out += (val_v && val_v->as_bool()) ? "true" : "false";
    return;
  }

  if (kind == "NullLiteral") { out += "nullptr"; return; }
  if (kind == "ThisExpr")    { out += "this";    return; }

  if (kind == "Identifier" || kind == "TypeRef" || kind == "TemplateRef" || kind == "NamespaceRef") {
    out += name;
    return;
  }

  //─── Operators ───────────────────────────────────────────────────────────

  if (kind == "BinaryExpr") {
    const JsonValue* op_v     = node.as_object().get("op");
    std::string_view op       = op_v ? op_v->as_string() : "+";
    const JsonValue* children = node.as_object().get("children");
    if (children && children->arr_val.items.size() == 2) {
      node_to_source(out, children->arr_val.items[0], indent);
      out += ' '; out += op; out += ' ';
      node_to_source(out, children->arr_val.items[1], indent);
    }
    return;
  }

  if (kind == "UnaryExpr") {
    const JsonValue* op_v     = node.as_object().get("op");
    std::string_view op       = op_v ? op_v->as_string() : "-";
    const JsonValue* children = node.as_object().get("children");
    if (children && !children->arr_val.items.empty()) {
      out += op;
      node_to_source(out, children->arr_val.items[0], indent);
    }
    return;
  }

  if (kind == "CompoundAssignment") {
    const JsonValue* op_v     = node.as_object().get("op");
    std::string_view op       = op_v ? op_v->as_string() : "+=";
    const JsonValue* children = node.as_object().get("children");
    if (children && children->arr_val.items.size() == 2) {
      node_to_source(out, children->arr_val.items[0], indent);
      out += ' '; out += op; out += ' ';
      node_to_source(out, children->arr_val.items[1], indent);
    }
    return;
  }

  if (kind == "CallExpr" || kind == "OperatorCallExpr") {
    const JsonValue* children = node.as_object().get("children");
    if (!children || children->arr_val.items.empty()) {
      out += name; out += "()";
      return;
    }
    node_to_source(out, children->arr_val.items[0], indent);
    out += '(';
    for (size_t i = 1; i < children->arr_val.items.size(); i++) {
      if (i > 1) out += ", ";
      node_to_source(out, children->arr_val.items[i], indent);
    }
    out += ')';
    return;
  }

  if (kind == "MemberExpr") {
    const JsonValue* arrow_v  = node.as_object().get("arrow");
    const char*      op       = (arrow_v && arrow_v->as_bool()) ? "->" : ".";
    const JsonValue* children = node.as_object().get("children");
    if (children && !children->arr_val.items.empty()) {
      node_to_source(out, children->arr_val.items[0], indent);
      out += op;
    }
    out += name;
    return;
  }

  if (kind == "SubscriptExpr") {
    const JsonValue* children = node.as_object().get("children");
    if (children && children->arr_val.items.size() == 2) {
      node_to_source(out, children->arr_val.items[0], indent);
      out += '[';
      node_to_source(out, children->arr_val.items[1], indent);
      out += ']';
    }
    return;
  }

  if (kind == "ParenExpr") {
    const JsonValue* children = node.as_object().get("children");
    out += '(';
    if (children && !children->arr_val.items.empty())
      node_to_source(out, children->arr_val.items[0], indent);
    out += ')';
    return;
  }

  if (kind == "TernaryExpr") {
    const JsonValue* children = node.as_object().get("children");
    if (children && children->arr_val.items.size() == 3) {
      node_to_source(out, children->arr_val.items[0], indent);
      out += " ? ";
      node_to_source(out, children->arr_val.items[1], indent);
      out += " : ";
      node_to_source(out, children->arr_val.items[2], indent);
    }
    return;
  }

  //─── Statements ──────────────────────────────────────────────────────────

  if (kind == "Block") {
    const JsonValue* children = node.as_object().get("children");
    if (!children || children->arr_val.items.empty()) { out += "{}"; return; }
    out += "{\n";
    for (auto& child : children->arr_val.items) {
      append_indent(out, indent + 1);
      node_to_source(out, child, indent + 1);
      out += ";\n";
    }
    append_indent(out, indent);
    out += '}';
    return;
  }

  if (kind == "ReturnStmt") {
    const JsonValue* children = node.as_object().get("children");
    if (!children || children->arr_val.items.empty()) { out += "return"; return; }
    out += "return ";
    node_to_source(out, children->arr_val.items[0], indent);
    return;
  }

  if (kind == "IfStmt") {
    const JsonValue* children = node.as_object().get("children");
    if (!children || children->arr_val.items.size() < 2) return;
    out += "if (";
    node_to_source(out, children->arr_val.items[0], indent);
    out += ") ";
    node_to_source(out, children->arr_val.items[1], indent);
    if (children->arr_val.items.size() > 2) {
      out += " else ";
      node_to_source(out, children->arr_val.items[2], indent);
    }
    return;
  }

  if (kind == "WhileStmt") {
    const JsonValue* children = node.as_object().get("children");
    if (!children || children->arr_val.items.size() < 2) return;
    out += "while (";
    node_to_source(out, children->arr_val.items[0], indent);
    out += ") ";
    node_to_source(out, children->arr_val.items[1], indent);
    return;
  }

  if (kind == "ForStmt") {
    const JsonValue* children = node.as_object().get("children");
    if (!children || children->arr_val.items.size() < 2) return;
    size_t n = children->arr_val.items.size();
    out += "for (";
    for (size_t i = 0; i + 1 < n; i++) {
      if (i > 0) out += "; ";
      node_to_source(out, children->arr_val.items[i], indent);
    }
    out += ") ";
    node_to_source(out, children->arr_val.items[n - 1], indent);
    return;
  }

  if (kind == "ForRangeStmt") {
    const JsonValue* children = node.as_object().get("children");
    if (!children || children->arr_val.items.size() < 2) return;
    size_t n = children->arr_val.items.size();
    out += "for (";
    node_to_source(out, children->arr_val.items[0], indent);
    out += " : ";
    if (n > 2) node_to_source(out, children->arr_val.items[1], indent);
    out += ") ";
    node_to_source(out, children->arr_val.items[n - 1], indent);
    return;
  }

  if (kind == "DoStmt") {
    const JsonValue* children = node.as_object().get("children");
    if (!children || children->arr_val.items.size() < 2) return;
    out += "do ";
    node_to_source(out, children->arr_val.items[0], indent);
    out += " while (";
    node_to_source(out, children->arr_val.items[1], indent);
    out += ')';
    return;
  }

  if (kind == "SwitchStmt") {
    const JsonValue* children = node.as_object().get("children");
    if (!children || children->arr_val.items.empty()) return;
    out += "switch (";
    node_to_source(out, children->arr_val.items[0], indent);
    out += ") {\n";
    for (size_t i = 1; i < children->arr_val.items.size(); i++)
      node_to_source(out, children->arr_val.items[i], indent + 1);
    append_indent(out, indent);
    out += '}';
    return;
  }

  if (kind == "CaseStmt") {
    const JsonValue* children = node.as_object().get("children");
    if (!children || children->arr_val.items.empty()) return;
    append_indent(out, indent);
    out += "case ";
    node_to_source(out, children->arr_val.items[0], indent);
    out += ":\n";
    for (size_t i = 1; i < children->arr_val.items.size(); i++) {
      append_indent(out, indent + 1);
      node_to_source(out, children->arr_val.items[i], indent + 1);
      out += ";\n";
    }
    return;
  }

  if (kind == "DefaultStmt") {
    append_indent(out, indent);
    out += "default:\n";
    const JsonValue* children = node.as_object().get("children");
    if (children) {
      for (auto& child : children->arr_val.items) {
        append_indent(out, indent + 1);
        node_to_source(out, child, indent + 1);
        out += ";\n";
      }
    }
    return;
  }

  if (kind == "BreakStmt")    { out += "break";    return; }
  if (kind == "ContinueStmt") { out += "continue"; return; }

  //─── Declarations ────────────────────────────────────────────────────────

  if (kind == "FunctionDef") {
    const JsonValue* type_node = node.as_object().get("type_node");
    std::string_view ret_type  = type_node ? type_node->as_object().get("name")->as_string() : "void";
    const JsonValue* children  = node.as_object().get("children");
    out += ret_type; out += ' '; out += name; out += '(';
    if (children) {
      bool first_param = true;
      for (auto& child : children->arr_val.items) {
        const JsonValue* ck = child.as_object().get("kind");
        if (ck && ck->as_string() == "Param") {
          if (!first_param) out += ", ";
          first_param = false;
          const JsonValue* ptype = child.as_object().get("type_node");
          std::string_view pt = (ptype && ptype->as_object().get("name"))
                                  ? ptype->as_object().get("name")->as_string() : "auto";
          const JsonValue* pname = child.as_object().get("name");
          std::string_view pn = pname ? pname->as_string() : "_";
          out += pt; out += ' '; out += pn;
        } else if (ck && ck->as_string() == "Block") {
          out += ") ";
          node_to_source(out, child, indent);
          return;
        }
      }
    }
    out += ')';
    return;
  }

  if (kind == "VarDecl") {
    const JsonValue* type_node = node.as_object().get("type_node");
    std::string_view type_s = (type_node && type_node->as_object().get("name"))
                                ? type_node->as_object().get("name")->as_string() : "auto";
    out += type_s; out += ' '; out += name;
    const JsonValue* children = node.as_object().get("children");
    if (children && !children->arr_val.items.empty()) {
      out += " = ";
      node_to_source(out, children->arr_val.items[0], indent);
    }
    return;
  }

  if (kind == "DeclStmt") {
    children_to_source(out, node, indent, ", ");
    return;
  }

  if (kind == "ClassDef" || kind == "StructDef" || kind == "ClassTemplateDef") {
    out += (kind == "StructDef") ? "struct " : "class ";
    out += name; out += " {\n";
    const JsonValue* children = node.as_object().get("children");
    if (children) {
      for (auto& child : children->arr_val.items) {
        append_indent(out, indent + 1);
        node_to_source(out, child, indent + 1);
        out += ";\n";
      }
    }
    append_indent(out, indent);
    out += '}';
    return;
  }

  if (kind == "EnumDef") {
    out += "enum "; out += name; out += " {\n";
    const JsonValue* children = node.as_object().get("children");
    if (children) {
      for (size_t i = 0; i < children->arr_val.items.size(); i++) {
        if (i > 0) out += ",\n";
        append_indent(out, indent + 1);
        node_to_source(out, children->arr_val.items[i], indent + 1);
      }
    }
    out += '\n';
    append_indent(out, indent);
    out += '}';
    return;
  }

  if (kind == "EnumConstant") { out += name; return; }

  if (kind == "NamespaceDef") {
    out += "namespace "; out += name; out += " {\n";
    const JsonValue* children = node.as_object().get("children");
    if (children) {
      for (auto& child : children->arr_val.items) {
        append_indent(out, indent + 1);
        node_to_source(out, child, indent + 1);
        out += '\n';
      }
    }
    append_indent(out, indent);
    out += '}';
    return;
  }

  if (kind == "IncludeDirective") {
    const JsonValue* system_v = node.as_object().get("system");
    bool system = system_v && system_v->as_bool();
    if (system) { out += "#include <"; out += name; out += '>'; }
    else        { out += "#include \""; out += name; out += '"'; }
    return;
  }

  if (kind == "UsingDecl" || kind == "UsingDirective") {
    out += "using "; out += name;
    return;
  }

  if (kind == "FieldDecl") {
    const JsonValue* type_node = node.as_object().get("type_node");
    std::string_view type_s = (type_node && type_node->as_object().get("name"))
                                ? type_node->as_object().get("name")->as_string() : "auto";
    out += type_s; out += ' '; out += name;
    return;
  }

  if (kind == "AccessSpec") {
    const JsonValue* access_v = node.as_object().get("access");
    out += access_v ? access_v->as_string() : "public";
    out += ':';
    return;
  }

  if (kind == "BaseSpec") {
    const JsonValue* access_v = node.as_object().get("access");
    out += access_v ? access_v->as_string() : "public";
    out += ' '; out += name;
    return;
  }

  //─── Misc ────────────────────────────────────────────────────────────────

  if (kind == "TryStmt") {
    const JsonValue* children = node.as_object().get("children");
    if (!children || children->arr_val.items.empty()) return;
    out += "try ";
    node_to_source(out, children->arr_val.items[0], indent);
    for (size_t i = 1; i < children->arr_val.items.size(); i++) {
      out += ' ';
      node_to_source(out, children->arr_val.items[i], indent);
    }
    return;
  }

  if (kind == "CatchClause") {
    const JsonValue* children = node.as_object().get("children");
    if (!children || children->arr_val.items.size() < 2) {
      out += "catch (...) {}";
      return;
    }
    out += "catch (";
    node_to_source(out, children->arr_val.items[0], indent);
    out += ") ";
    node_to_source(out, children->arr_val.items[1], indent);
    return;
  }

  if (kind == "ThrowExpr") {
    const JsonValue* children = node.as_object().get("children");
    if (!children || children->arr_val.items.empty()) { out += "throw"; return; }
    out += "throw ";
    node_to_source(out, children->arr_val.items[0], indent);
    return;
  }

  if (kind == "LambdaExpr") {
    const JsonValue* children = node.as_object().get("children");
    if (!children) { out += "[](){}"; return; }
    out += '[';
    // Collect params (non-Block children), then body (Block child)
    size_t block_idx = children->arr_val.items.size();
    for (size_t i = 0; i < children->arr_val.items.size(); i++) {
      const JsonValue* ck = children->arr_val.items[i].as_object().get("kind");
      if (ck && ck->as_string() == "Block") { block_idx = i; break; }
    }
    out += "](";
    for (size_t i = 0; i < block_idx; i++) {
      if (i > 0) out += ", ";
      node_to_source(out, children->arr_val.items[i], indent);
    }
    out += ") ";
    if (block_idx < children->arr_val.items.size())
      node_to_source(out, children->arr_val.items[block_idx], indent);
    return;
  }

  if (kind == "NewExpr") {
    out += "new "; out += name; out += '(';
    const JsonValue* children = node.as_object().get("children");
    if (children) {
      for (size_t i = 0; i < children->arr_val.items.size(); i++) {
        if (i > 0) out += ", ";
        node_to_source(out, children->arr_val.items[i], indent);
      }
    }
    out += ')';
    return;
  }

  if (kind == "DeleteExpr") {
    const JsonValue* children = node.as_object().get("children");
    if (children && !children->arr_val.items.empty()) {
      out += "delete ";
      node_to_source(out, children->arr_val.items[0], indent);
    } else {
      out += "delete";
    }
    return;
  }

  if (kind == "InitListExpr") {
    out += '{';
    const JsonValue* children = node.as_object().get("children");
    if (children) {
      for (size_t i = 0; i < children->arr_val.items.size(); i++) {
        if (i > 0) out += ", ";
        node_to_source(out, children->arr_val.items[i], indent);
      }
    }
    out += '}';
    return;
  }

  if (kind == "Unsupported" || kind == "UnexposedExpr") {
    const JsonValue* text_v = node.as_object().get("text");
    if (text_v) out += text_v->as_string();
    return;
  }

  if (kind == "EmptyStmt") return;

  if (kind == "Param") {
    const JsonValue* type_node = node.as_object().get("type_node");
    std::string_view type_s = (type_node && type_node->as_object().get("name"))
                                ? type_node->as_object().get("name")->as_string() : "auto";
    out += type_s; out += ' '; out += name;
    return;
  }

  if (kind == "TypeAlias" || kind == "TypedefDecl") {
    out += "using "; out += name; out += " = /* ... */";
    return;
  }

  // UnionDef — like struct
  if (kind == "UnionDef") {
    out += "union "; out += name; out += " {\n";
    const JsonValue* children = node.as_object().get("children");
    if (children) {
      for (auto& child : children->arr_val.items) {
        append_indent(out, indent + 1);
        node_to_source(out, child, indent + 1);
        out += ";\n";
      }
    }
    append_indent(out, indent);
    out += '}';
    return;
  }

  // StaticAssert, ConceptDecl, RequiresExpr, AsmStmt, LinkageSpec,
  // TypeAliasTemplate, PackExpansionExpr, SizeofExpr, UnexposedDecl,
  // FriendDecl, Attribute, MemberRef, OverloadedDeclRef,
  // TemplateTemplateParam — emit from text field
  if (kind == "StaticAssert" || kind == "ConceptDecl" || kind == "RequiresExpr" ||
      kind == "AsmStmt" || kind == "LinkageSpec" || kind == "TypeAliasTemplate" ||
      kind == "PackExpansionExpr" || kind == "SizeofExpr" || kind == "UnexposedDecl" ||
      kind == "FriendDecl" || kind == "Attribute" || kind == "MemberRef" ||
      kind == "OverloadedDeclRef" || kind == "TemplateTemplateParam") {
    const JsonValue* text_v = node.as_object().get("text");
    if (text_v) out += text_v->as_string();
    else        out += name;
    return;
  }

  children_to_source(out, node, indent, " ");
}

//─── Bridge modes ────────────────────────────────────────────────────────────

static bool has_errors(CXTranslationUnit tu) {
  unsigned num_diag = clang_getNumDiagnostics(tu);
  for (unsigned i = 0; i < num_diag; i++) {
    CXDiagnostic         diag     = clang_getDiagnostic(tu, i);
    CXDiagnosticSeverity severity = clang_getDiagnosticSeverity(diag);
    clang_disposeDiagnostic(diag);
    if (severity == CXDiagnostic_Fatal || severity == CXDiagnostic_Error)
      return true;
  }
  return false;
}

static std::set<std::string> collect_undeclared_ids(CXTranslationUnit tu) {
  std::set<std::string> ids;
  unsigned num_diag = clang_getNumDiagnostics(tu);
  for (unsigned i = 0; i < num_diag; i++) {
    CXDiagnostic         diag     = clang_getDiagnostic(tu, i);
    CXDiagnosticSeverity severity = clang_getDiagnosticSeverity(diag);
    if (severity == CXDiagnostic_Fatal || severity == CXDiagnostic_Error) {
      std::string msg = to_string(clang_getDiagnosticSpelling(diag));
      // "use of undeclared identifier 'x'"
      // "unknown type name 'x'"
      auto extract_quoted = [&](const std::string& prefix) {
        auto pos = msg.find(prefix);
        if (pos == std::string::npos) return;
        pos += prefix.size();
        auto q1 = msg.find('\'', pos);
        if (q1 == std::string::npos) return;
        auto q2 = msg.find('\'', q1 + 1);
        if (q2 == std::string::npos || q2 <= q1 + 1) return;
        std::string id = msg.substr(q1 + 1, q2 - q1 - 1);
        bool valid = true;
        for (char c : id) {
          if (!std::isalnum(static_cast<unsigned char>(c)) && c != '_') {
            valid = false;
            break;
          }
        }
        if (valid && !id.empty()) ids.insert(std::move(id));
      };
      extract_quoted("use of undeclared identifier");
      extract_quoted("unknown type name");
    }
    clang_disposeDiagnostic(diag);
  }
  return ids;
}

static std::string first_error_msg(CXTranslationUnit tu) {
  unsigned num_diag = clang_getNumDiagnostics(tu);
  for (unsigned i = 0; i < num_diag; i++) {
    CXDiagnostic         diag     = clang_getDiagnostic(tu, i);
    CXDiagnosticSeverity severity = clang_getDiagnosticSeverity(diag);
    if (severity == CXDiagnostic_Fatal || severity == CXDiagnostic_Error) {
      std::string      msg  = to_string(clang_getDiagnosticSpelling(diag));
      CXSourceLocation loc  = clang_getDiagnosticLocation(diag);
      unsigned         line = 0;
      clang_getSpellingLocation(loc, nullptr, &line, nullptr, nullptr);
      clang_disposeDiagnostic(diag);
      std::string result;
      result.reserve(128);
      result += "{\"ok\":false,\"error\":{\"type\":\"SyntaxError\",\"msg\":";
      json_string(result, msg);
      if (line > 0) {
        result += ",\"line\":";
        append_uint(result, line);
      }
      result += "}}";
      return result;
    }
    clang_disposeDiagnostic(diag);
  }
  return "{\"ok\":false,\"error\":{\"type\":\"SyntaxError\",\"msg\":\"unknown error\"}}";
}

// User-specified include paths (from -I CLI args).
static std::vector<std::string> g_user_include_paths;

// Source file extensions for compilation context discovery.
// Defaults to .cpp, .cc, .cxx, .c; extended via -x/--extensions.
static std::vector<std::string> g_source_extensions = {".cpp", ".cc", ".cxx", ".c"};

// Split a colon-delimited string into individual paths.
static void split_include_paths(const char* spec, std::vector<std::string>& out) {
  std::string_view sv(spec);
  size_t pos = 0;
  while (pos < sv.size()) {
    size_t sep = sv.find(':', pos);
    if (sep == std::string_view::npos) sep = sv.size();
    if (sep > pos) out.emplace_back(sv.substr(pos, sep - pos));
    pos = sep + 1;
  }
}

// Discover clang's resource directory for its built-in headers.
// These must come first to shadow GCC intrinsic headers that libclang can't parse.
//─── System include path cache ───────────────────────────────────────────────
// Discovering system include paths requires shelling out to g++ and clang++,
// which takes ~60ms. We cache the result under XDG_CACHE_HOME/metastatic/cpp/
// and invalidate when the compiler fingerprint changes.

static std::string cache_dir() {
  const char* xdg = std::getenv("XDG_CACHE_HOME");
  if (xdg && *xdg) return std::string(xdg) + "/metastatic/cpp";
  const char* home = std::getenv("HOME");
  if (home && *home) return std::string(home) + "/.cache/metastatic/cpp";
  return "";
}

static bool mkdirs(const std::string& path) {
  if (path.empty()) return false;
  struct stat st;
  if (stat(path.c_str(), &st) == 0) return true;
  auto slash = path.find_last_of('/');
  if (slash != std::string::npos && slash > 0)
    mkdirs(path.substr(0, slash));
  return mkdir(path.c_str(), 0755) == 0 || errno == EEXIST;
}

static std::string compiler_fingerprint() {
  std::string fp;
  const char* cxx = std::getenv("CXX");
  if (cxx) { fp += "CXX="; fp += cxx; fp += '\n'; }

  for (auto cmd : {"g++ --version 2>/dev/null | head -1",
                    "clang++ --version 2>/dev/null | head -1"}) {
    FILE* pipe = popen(cmd, "r");
    if (!pipe) continue;
    char buf[256];
    if (fgets(buf, sizeof(buf), pipe)) fp += buf;
    pclose(pipe);
  }

  // Simple hash — djb2
  unsigned long hash = 5381;
  for (char c : fp) hash = hash * 33 + static_cast<unsigned char>(c);

  char hex[20];
  auto [p, _] = std::to_chars(hex, hex + sizeof(hex), hash, 16);
  return std::string(hex, p);
}

static bool load_cached_paths(std::vector<std::string>& paths) {
  std::string dir = cache_dir();
  if (dir.empty()) return false;

  std::string cache_path = dir + "/system_includes.cache";
  std::ifstream f(cache_path);
  if (!f) return false;

  std::string line;
  // First line: fingerprint
  if (!std::getline(f, line)) return false;
  std::string expected_fp = compiler_fingerprint();
  if (line != expected_fp) return false;

  while (std::getline(f, line)) {
    if (!line.empty()) {
      struct stat st;
      if (stat(line.c_str(), &st) != 0) return false;
      paths.push_back(std::move(line));
    }
  }
  return !paths.empty();
}

static void save_cached_paths(const std::vector<std::string>& paths) {
  std::string dir = cache_dir();
  if (dir.empty()) return;
  if (!mkdirs(dir)) return;

  std::string cache_path = dir + "/system_includes.cache";
  std::ofstream f(cache_path, std::ios::trunc);
  if (!f) return;

  f << compiler_fingerprint() << '\n';
  for (auto& p : paths) f << p << '\n';
}

static std::string clang_resource_include_dir() {
  const char* compilers[] = {"clang++", "clang"};
  for (auto compiler : compilers) {
    std::string cmd = std::string(compiler) + " -print-resource-dir 2>/dev/null";
    FILE* pipe = popen(cmd.c_str(), "r");
    if (!pipe) continue;
    char buf[512];
    std::string dir;
    if (fgets(buf, sizeof(buf), pipe)) {
      std::string_view sv(buf);
      auto end = sv.find_last_not_of(" \t\r\n");
      if (end != std::string_view::npos)
        dir = std::string(sv.substr(0, end + 1)) + "/include";
    }
    pclose(pipe);
    if (!dir.empty()) {
      struct stat st;
      if (stat(dir.c_str(), &st) == 0) return dir;
    }
  }
  return "";
}

// Discover system include paths by querying the C++ compiler.
// Uses a file-system cache under XDG_CACHE_HOME/metastatic/cpp/ to avoid
// re-running compiler subprocesses on every invocation (~60ms savings).
// Thread-safe.
static const std::vector<std::string>& system_include_paths() {
  static std::vector<std::string> paths;
  static std::once_flag flag;
  std::call_once(flag, [] {
    // Try the file-system cache first
    if (load_cached_paths(paths)) return;

    // Cache miss — discover by shelling out to compilers.
    // Add clang's resource dir first so its intrinsic headers shadow GCC's.
    std::string clang_inc = clang_resource_include_dir();
    if (!clang_inc.empty()) paths.push_back(std::move(clang_inc));

    // Then add the system compiler's search paths
    const char* compilers[] = {nullptr, "g++", "c++", "clang++"};
    compilers[0] = std::getenv("CXX");

    for (auto compiler : compilers) {
      if (!compiler || !*compiler) continue;

      std::string cmd = std::string(compiler) +
        " -x c++ -E -v /dev/null 2>&1";
      FILE* pipe = popen(cmd.c_str(), "r");
      if (!pipe) continue;

      char buf[1024];
      bool in_search = false;
      bool found_any = false;
      while (fgets(buf, sizeof(buf), pipe)) {
        std::string_view line(buf);
        if (line.find("#include <...> search starts here:") != std::string_view::npos) {
          in_search = true;
          continue;
        }
        if (line.find("End of search list") != std::string_view::npos) break;
        if (in_search) {
          size_t start = line.find_first_not_of(" \t\r\n");
          size_t end   = line.find_last_not_of(" \t\r\n");
          if (start != std::string_view::npos && end != std::string_view::npos) {
            paths.emplace_back(line.substr(start, end - start + 1));
            found_any = true;
          }
        }
      }
      pclose(pipe);
      if (found_any) break;
    }

    // Persist for future invocations
    save_cached_paths(paths);
  });
  return paths;
}

//─── Header dependency resolution ───────────────────────────────────────────
// When parsing a standalone header file, missing symbols from sibling headers
// cause libclang errors. These functions resolve the header's transitive
// #include "..." dependencies and build a synthetic compilation unit that
// includes them all, giving libclang full context.

static bool file_exists(const std::string& path) {
  struct stat st;
  return stat(path.c_str(), &st) == 0;
}

static std::string dir_of(const std::string& path) {
  auto slash = path.find_last_of('/');
  return (slash != std::string::npos) ? path.substr(0, slash) : ".";
}

// Resolve a quoted #include "file" against search directories.
static std::string resolve_include(const std::string& name,
                                   const std::string& from_dir,
                                   const std::vector<std::string>& search_dirs) {
  // First check relative to the including file's directory
  std::string candidate = from_dir + "/" + name;
  if (file_exists(candidate)) return candidate;

  // Then check user include paths
  for (auto& dir : search_dirs) {
    candidate = dir + "/" + name;
    if (file_exists(candidate)) return candidate;
  }
  return "";
}

//─── In-memory caches for header dependency resolution ──────────────────────
// When parsing multiple headers in parallel, the same files are read and
// scanned repeatedly (e.g. every header probes the same .cpp files).
// These caches eliminate redundant I/O and include-scanning.

struct FileIncludes {
  std::string               content;
  std::vector<std::string>  local_includes;
};

static struct IncludeCache {
  std::shared_mutex                                    mu;
  std::unordered_map<std::string, FileIncludes>        files;
  std::unordered_map<std::string, std::vector<std::string>> dirs;
} g_include_cache;

// Forward declarations — defined just below.
static std::vector<std::string> scan_local_includes(const std::string& source);
static std::vector<std::string> list_files(const std::string& dir,
                                           const std::vector<std::string_view>& extensions);

static const FileIncludes& cached_file_includes(const std::string& path) {
  {
    std::shared_lock lock(g_include_cache.mu);
    auto it = g_include_cache.files.find(path);
    if (it != g_include_cache.files.end()) return it->second;
  }
  std::string content = read_file(path.c_str());
  auto includes = scan_local_includes(content);

  std::unique_lock lock(g_include_cache.mu);
  auto [it, _] = g_include_cache.files.try_emplace(
      path, FileIncludes{std::move(content), std::move(includes)});
  return it->second;
}

static const std::vector<std::string>& cached_dir_listing(
    const std::string& dir,
    const std::vector<std::string_view>& extensions) {
  {
    std::shared_lock lock(g_include_cache.mu);
    auto it = g_include_cache.dirs.find(dir);
    if (it != g_include_cache.dirs.end()) return it->second;
  }
  auto files = list_files(dir, extensions);

  std::unique_lock lock(g_include_cache.mu);
  auto [it, _] = g_include_cache.dirs.try_emplace(dir, std::move(files));
  return it->second;
}

// Extract #include "..." directives from source text (not <> system includes).
static std::vector<std::string> scan_local_includes(const std::string& source) {
  std::vector<std::string> includes;
  size_t pos = 0;
  while (pos < source.size()) {
    size_t nl = source.find('\n', pos);
    if (nl == std::string::npos) nl = source.size();
    std::string_view line(source.data() + pos, nl - pos);

    // Skip leading whitespace
    size_t i = 0;
    while (i < line.size() && (line[i] == ' ' || line[i] == '\t')) i++;

    if (i < line.size() && line[i] == '#') {
      i++;
      while (i < line.size() && (line[i] == ' ' || line[i] == '\t')) i++;
      if (line.substr(i, 7) == "include") {
        i += 7;
        while (i < line.size() && (line[i] == ' ' || line[i] == '\t')) i++;
        if (i < line.size() && line[i] == '"') {
          i++;
          size_t close = line.find('"', i);
          if (close != std::string_view::npos)
            includes.emplace_back(line.substr(i, close - i));
        }
      }
    }
    pos = nl + 1;
  }
  return includes;
}

// List files matching extensions in a directory (non-recursive).
static std::vector<std::string> list_files(const std::string& dir,
                                           const std::vector<std::string_view>& extensions) {
  std::vector<std::string> result;
  DIR* d = opendir(dir.c_str());
  if (!d) return result;
  while (struct dirent* ent = readdir(d)) {
    std::string_view name(ent->d_name);
    for (auto ext : extensions) {
      if (name.size() > ext.size() && name.substr(name.size() - ext.size()) == ext) {
        result.push_back(dir + "/" + std::string(name));
        break;
      }
    }
  }
  closedir(d);
  return result;
}

// Check if `header_path` is reachable from a file's local #include chain.
static bool is_transitively_included(const std::string& from_path,
                                     const std::string& header_basename,
                                     const std::vector<std::string>& search_dirs,
                                     std::set<std::string>& visited) {
  if (visited.count(from_path)) return false;
  visited.insert(from_path);

  auto& fi = cached_file_includes(from_path);
  if (fi.content.empty()) return false;

  std::string from_dir = dir_of(from_path);
  for (auto& inc : fi.local_includes) {
    std::string_view sv(inc);
    if (sv == header_basename ||
        (sv.size() > header_basename.size() &&
         sv.substr(sv.size() - header_basename.size()) == std::string_view(header_basename)))
      return true;

    std::string resolved = resolve_include(inc, from_dir, search_dirs);
    if (!resolved.empty() && is_transitively_included(resolved, header_basename, search_dirs, visited))
      return true;
  }
  return false;
}

// Find a .cpp file that includes the target header (directly or transitively),
// and return all its #include lines followed by the target header.
static std::string find_compilation_context(const std::string& header_path,
                                            const std::vector<std::string>& search_dirs) {
  std::string header_basename;
  auto sl = header_path.find_last_of('/');
  header_basename = (sl != std::string::npos) ? header_path.substr(sl + 1) : header_path;

  // Collect .cpp files from the header's directory and all search dirs
  std::set<std::string> searched;
  std::vector<std::string_view> cpp_exts;
  for (auto& e : g_source_extensions) cpp_exts.emplace_back(e);

  std::vector<const std::vector<std::string>*> dir_listings;
  auto scan_dir = [&](const std::string& dir) {
    if (searched.count(dir)) return;
    searched.insert(dir);
    dir_listings.push_back(&cached_dir_listing(dir, cpp_exts));
  };

  scan_dir(dir_of(header_path));
  for (auto& d : search_dirs) scan_dir(d);

  // Search each .cpp for one that includes the target (directly or transitively)
  for (auto* listing : dir_listings) {
    for (auto& cpp_path : *listing) {
      std::set<std::string> visited;
      if (!is_transitively_included(cpp_path, header_basename, search_dirs, visited))
        continue;

      // Found a .cpp that reaches our header — extract all its #include lines
      // and append the target at the end
      auto& fi = cached_file_includes(cpp_path);
      std::string unit;
      unit.reserve(1024);
      size_t pos = 0;
      while (pos < fi.content.size()) {
        size_t nl = fi.content.find('\n', pos);
        if (nl == std::string::npos) nl = fi.content.size();
        std::string_view line(fi.content.data() + pos, nl - pos);

        size_t i = 0;
        while (i < line.size() && (line[i] == ' ' || line[i] == '\t')) i++;
        if (i < line.size() && line[i] == '#') {
          i++;
          while (i < line.size() && (line[i] == ' ' || line[i] == '\t')) i++;
          if (line.substr(i, 7) == "include") {
            unit.append(line);
            unit += '\n';
          }
        }
        pos = nl + 1;
      }

      unit += "#include \"";
      unit += header_path;
      unit += "\"\n";
      return unit;
    }
  }
  return "";
}

// Build a synthetic compilation unit for a header file.
// Strategy 1: Find a .cpp that includes this header and use its preamble.
// Strategy 2: Collect transitive #include "..." dependencies via DFS.
static std::string build_synthetic_unit(const std::string& filepath,
                                        const std::vector<std::string>& search_dirs) {
  // Strategy 1: Use a real .cpp file's include context
  std::string from_cpp = find_compilation_context(filepath, search_dirs);
  if (!from_cpp.empty()) return from_cpp;

  // Strategy 2: Transitive dependency walk (DFS)
  std::set<std::string> visited;
  std::vector<std::string> order;
  std::function<void(const std::string&)> collect_dfs;
  collect_dfs = [&](const std::string& path) {
    if (visited.count(path)) return;
    visited.insert(path);
    auto& fi = cached_file_includes(path);
    if (fi.content.empty()) return;
    std::string from_dir = dir_of(path);
    for (auto& inc : fi.local_includes) {
      std::string resolved = resolve_include(inc, from_dir, search_dirs);
      if (!resolved.empty()) collect_dfs(resolved);
    }
    order.push_back(path);
  };
  collect_dfs(filepath);

  if (order.size() <= 1) return "";

  std::string unit;
  unit.reserve(order.size() * 64);
  for (auto& dep : order) {
    unit += "#include \"";
    unit += dep;
    unit += "\"\n";
  }
  return unit;
}

static bool is_header_file(const char* filepath) {
  std::string_view p(filepath);
  return p.size() > 2 &&
    (p.ends_with(".h") || p.ends_with(".hpp") || p.ends_with(".hxx") || p.ends_with(".ipp") || p.ends_with(".hh"));
}

// Parse source text through libclang.
// When filter_filepath is set (non-null, non-empty), AST nodes are filtered
// to that file instead of filepath — used for synthetic compilation units
// where filepath is a temporary .cpp but we want nodes from the target header.
static std::string parse_source(const std::string& source, const char* filepath,
                                const char* filter_filepath = nullptr) {
  CXIndex index = clang_createIndex(0, 0);

  // Build argument list: fixed args + system include paths
  std::vector<std::string> arg_strings = {"-x", "c++", METASTATIC_CXX_STD, "-fparse-all-comments"};
  for (auto& p : system_include_paths()) {
    arg_strings.push_back("-isystem");
    arg_strings.push_back(p);
  }

  // Add include path for the source file's directory
  std::string_view src_path(filepath);
  auto slash = src_path.find_last_of('/');
  if (slash != std::string_view::npos) {
    arg_strings.push_back("-I");
    arg_strings.emplace_back(src_path.substr(0, slash));
  }

  // Add user-specified include paths (from -I CLI args or env var)
  for (auto& p : g_user_include_paths) {
    arg_strings.push_back("-I");
    arg_strings.push_back(p);
  }

  std::vector<const char*> args;
  args.reserve(arg_strings.size());
  for (auto& s : arg_strings) args.push_back(s.c_str());

  CXUnsavedFile unsaved;
  unsaved.Filename = filepath;
  unsaved.Contents = source.c_str();
  unsaved.Length   = source.size();

  CXTranslationUnit tu  = nullptr;
  CXErrorCode       err = clang_parseTranslationUnit2(
    index, filepath, args.data(), static_cast<int>(args.size()),
    &unsaved, 1,
    CXTranslationUnit_DetailedPreprocessingRecord,
    &tu);

  if (err != CXError_Success || !tu) {
    clang_disposeIndex(index);
    return "";
  }

  if (has_errors(tu)) {
    std::string msg = first_error_msg(tu);
    clang_disposeTranslationUnit(tu);
    clang_disposeIndex(index);
    return msg;
  }

  // Determine which file to filter AST nodes to
  const char* ast_file = (filter_filepath && *filter_filepath) ? filter_filepath : filepath;

  CXCursor root      = clang_getTranslationUnitCursor(tu);
  CXFile   main_file = clang_getFile(tu, ast_file);
  Span     rspan     = cursor_span(root);

  std::string ast;
  ast.reserve(4096);
  ast += "{\"kind\":\"File\",\"span\":";
  rspan.to_json(ast);
  ast += ",\"name\":";
  json_string(ast, ast_file);

  {
    size_t mark = ast.size();
    ast += ",\"children\":";
    bool has = children_json(ast, root, tu, 0, main_file);
    if (!has) ast.resize(mark);
  }
  ast += '}';

  clang_disposeTranslationUnit(tu);
  clang_disposeIndex(index);

  std::string result;
  result.reserve(ast.size() + 32);
  result += "{\"ok\":true,\"ast\":";
  result += ast;
  result += '}';
  return result;
}

static std::string do_parse(const char* filepath) {
  std::string source = read_file(filepath);
  if (source.empty())
    return "{\"ok\":false,\"error\":{\"type\":\"IOError\",\"msg\":\"Failed to read source file\"}}";

  std::string result = parse_source(source, filepath);
  if (!result.empty() && result.find("\"ok\":true") != std::string::npos)
    return result;

  // For header files, try building a synthetic compilation unit that
  // #include's transitive dependencies before the target header.
  if (is_header_file(filepath)) {
    std::vector<std::string> search_dirs;
    search_dirs.push_back(dir_of(filepath));
    for (auto& p : g_user_include_paths) search_dirs.push_back(p);

    std::string unit = build_synthetic_unit(filepath, search_dirs);
    if (!unit.empty()) {
      std::string synth_path = dir_of(filepath) + "/_metastatic_synth_.cpp";
      std::string synth_result = parse_source(unit, synth_path.c_str(), filepath);
      if (!synth_result.empty() && synth_result.find("\"ok\":true") != std::string::npos)
        return synth_result;
    }
  }

  // Try wrapping as an expression, iteratively declaring undeclared identifiers.
  // Two passes: first with `int x;` (for arithmetic), then with `int x(...);`
  // (for function calls) if the first doesn't converge.
  std::set<std::string> declared;
  std::string wrapped_result;

  auto try_wrap = [&](bool as_functions) -> bool {
    declared.clear();
    for (int attempt = 0; attempt < 8; attempt++) {
      std::string wrapped;
      for (auto& id : declared)
        wrapped += as_functions ? ("int " + id + "(...);\n") : ("int " + id + ";\n");
      wrapped += "auto _metastatic_expr_ = (" + source + ");\n";

      std::vector<std::string> arg_strings = {"-x", "c++", METASTATIC_CXX_STD, "-fsyntax-only"};
      for (auto& p : system_include_paths()) {
        arg_strings.push_back("-isystem");
        arg_strings.push_back(p);
      }
      for (auto& p : g_user_include_paths) {
        arg_strings.push_back("-I");
        arg_strings.push_back(p);
      }
      std::vector<const char*> cargs;
      for (auto& s : arg_strings) cargs.push_back(s.c_str());

      CXIndex          idx = clang_createIndex(0, 0);
      CXUnsavedFile    uf  = {filepath, wrapped.c_str(), static_cast<unsigned long>(wrapped.size())};
      CXTranslationUnit tu = nullptr;
      clang_parseTranslationUnit2(idx, filepath, cargs.data(),
        static_cast<int>(cargs.size()), &uf, 1,
        CXTranslationUnit_DetailedPreprocessingRecord, &tu);

      if (!tu) { clang_disposeIndex(idx); return false; }

      if (!has_errors(tu)) {
        clang_disposeTranslationUnit(tu);
        clang_disposeIndex(idx);
        wrapped_result = parse_source(wrapped, filepath);
        return true;
      }

      auto new_ids = collect_undeclared_ids(tu);
      clang_disposeTranslationUnit(tu);
      clang_disposeIndex(idx);

      bool progress = false;
      for (auto& id : new_ids) {
        if (declared.insert(id).second)
          progress = true;
      }
      if (!progress) return false;
    }
    return false;
  };

  if (!try_wrap(false))
    try_wrap(true);

  if (wrapped_result.find("\"ok\":true") == std::string::npos)
    return result;

  size_t    pos    = 0;
  JsonValue parsed = parse_json(wrapped_result, pos);
  const JsonValue* ok_v = parsed.as_object().get("ok");
  if (!ok_v || !ok_v->as_bool()) return result;

  const JsonValue* ast_v = parsed.as_object().get("ast");
  if (!ast_v) return result;

  const JsonValue* children = ast_v->as_object().get("children");
  if (!children || children->arr_val.items.empty()) return result;

  for (auto& child : children->arr_val.items) {
    const JsonValue* kind_v = child.as_object().get("kind");
    if (!kind_v || kind_v->as_string() != "VarDecl") continue;

    const JsonValue* var_children = child.as_object().get("children");
    if (!var_children || var_children->arr_val.items.empty()) continue;

    const JsonValue* expr = &var_children->arr_val.items[0];
    const JsonValue* ek   = expr->as_object().get("kind");
    if (ek && ek->as_string() == "ParenExpr") {
      const JsonValue* pchildren = expr->as_object().get("children");
      if (pchildren && !pchildren->arr_val.items.empty())
        expr = &pchildren->arr_val.items[0];
    }

    std::function<void(std::string&, const JsonValue&)> to_json_str;
    to_json_str = [&](std::string& out, const JsonValue& v) {
      switch (v.type) {
        case JsonValue::Null:   out += "null"; return;
        case JsonValue::Bool:   out += v.bool_val ? "true" : "false"; return;
        case JsonValue::Number: {
          long long iv = static_cast<long long>(v.num_val);
          if (static_cast<double>(iv) == v.num_val)
            append_llong(out, iv);
          else
            append_double(out, v.num_val);
          return;
        }
        case JsonValue::String: json_string(out, v.str_val); return;
        case JsonValue::Array: {
          out += '[';
          for (size_t i = 0; i < v.arr_val.items.size(); i++) {
            if (i > 0) out += ',';
            to_json_str(out, v.arr_val.items[i]);
          }
          out += ']';
          return;
        }
        case JsonValue::Object: {
          out += '{';
          for (size_t i = 0; i < v.obj_val.keys.size(); i++) {
            if (i > 0) out += ',';
            json_string(out, v.obj_val.keys[i]);
            out += ':';
            to_json_str(out, v.obj_val.vals[i]);
          }
          out += '}';
          return;
        }
      }
    };

    std::string out;
    out.reserve(256);
    out += "{\"ok\":true,\"ast\":";
    to_json_str(out, *expr);
    out += '}';
    return out;
  }

  return result;
}

static std::string do_unparse(const char* filepath) {
  std::string contents = read_file(filepath);
  if (contents.empty())
    return "{\"ok\":false,\"error\":{\"type\":\"IOError\",\"msg\":\"Failed to read JSON file\"}}";

  size_t    pos  = 0;
  JsonValue root = parse_json(contents, pos);
  if (root.type != JsonValue::Object)
    return "{\"ok\":false,\"error\":{\"type\":\"JSONError\",\"msg\":\"Invalid JSON: expected object\"}}";

  std::string source;
  source.reserve(contents.size());
  node_to_source(source, root, 0);

  std::string result;
  result.reserve(source.size() + 32);
  result += "{\"ok\":true,\"source\":";
  json_string(result, source);
  result += '}';
  return result;
}

static std::string do_fmt(const char* filepath) {
  std::string parse_result = do_parse(filepath);
  size_t      pos          = 0;
  JsonValue   result       = parse_json(parse_result, pos);
  const JsonValue* ok_v  = result.as_object().get("ok");
  if (!ok_v || !ok_v->as_bool()) return parse_result;

  const JsonValue* ast_v = result.as_object().get("ast");
  if (!ast_v) return parse_result;

  std::string source;
  source.reserve(1024);
  node_to_source(source, *ast_v, 0);

  std::string out;
  out.reserve(source.size() + 32);
  out += "{\"ok\":true,\"source\":";
  json_string(out, source);
  out += '}';
  return out;
}

static std::string do_selftest() {
  const char* test_source = R"(
int add(int a, int b) {
    return a + b;
}
)";

  char tmpname[] = "/tmp/metastatic_cpp_selftest_XXXXXX";
  int  fd        = mkstemp(tmpname);
  if (fd < 0)
    return "{\"ok\":false,\"error\":{\"type\":\"IOError\",\"msg\":\"Cannot create temp file\"}}";

  std::string cpp_path = std::string(tmpname) + ".cpp";
  FILE*       f        = fopen(cpp_path.c_str(), "w");
  if (!f) {
    close(fd);
    unlink(tmpname);
    return "{\"ok\":false,\"error\":{\"type\":\"IOError\",\"msg\":\"Cannot write temp file\"}}";
  }
  fputs(test_source, f);
  fclose(f);
  close(fd);
  unlink(tmpname);

  std::string result = do_parse(cpp_path.c_str());
  unlink(cpp_path.c_str());

  size_t    pos    = 0;
  JsonValue parsed = parse_json(result, pos);
  const JsonValue* ok_v = parsed.as_object().get("ok");
  if (!ok_v || !ok_v->as_bool())
    return "{\"ok\":false,\"error\":{\"type\":\"SelftestError\",\"msg\":\"Parse of selftest source failed\"}}";

  std::string out;
  out.reserve(128);
  out += "{\"ok\":true,\"ast\":{\"status\":\"ok\",\"bridge\":\"libclang\",\"version\":";
  json_string(out, to_string(clang_getClangVersion()));
  out += "}}";
  return out;
}

//─── Main ────────────────────────────────────────────────────────────────────

static void print_help(const char* prog) {
  std::cerr
    << "Usage: " << prog << " <mode> [options] <file> [file ...]\n"
    << "\n"
    << "Modes:\n"
    << "  parse   <file ...>             Parse C++ source into JSON AST\n"
    << "  unparse <file ...>             Reconstruct source from JSON AST\n"
    << "  fmt     <file ...>             Parse and re-emit (normalize) C++ source\n"
    << "  selftest                       Verify the bridge is working\n"
    << "\n"
    << "Multiple files are processed in parallel (one JSON result per line).\n"
    << "\n"
    << "Options:\n"
    << "  -I <path>                      Add include search path (may be colon-delimited)\n"
    << "  -I<path>                       Same, without space\n"
    << "  -j<N>, --jobs <N>              Max parallel threads (default: nproc)\n"
    << "  -x, --extensions <exts>        Extra source-file extensions for context\n"
    << "                                 discovery (comma-separated, e.g. .hxx,.tpp)\n"
    << "  --clear-cache                  Remove cached system include paths and exit\n"
    << "  -h, --help                     Show this help\n"
    << "\n"
    << "Environment:\n"
    << "  METASTATIC_CPP_INCLUDE_PATHS   Colon-delimited include paths (fallback\n"
    << "                                 when no -I args are given)\n"
    << "  CXX                            Compiler used to discover system headers\n"
    << "  XDG_CACHE_HOME                 Base cache directory (default: ~/.cache)\n"
    << "\n"
    << "Cache:          " << cache_dir()        << "/system_includes.cache\n"
    << "Parse standard: " << METASTATIC_CXX_STD << " (detected at build time)\n";
}

// Dispatch a mode to the appropriate handler for a single file.
static std::string dispatch(std::string_view mode, const char* filepath) {
  if (mode == "parse")   return do_parse(filepath);
  if (mode == "unparse") return do_unparse(filepath);
  if (mode == "fmt")     return do_fmt(filepath);
  return "{\"ok\":false,\"error\":{\"type\":\"UsageError\",\"msg\":\"Unknown mode\"}}";
}

int main(int argc, char* argv[]) {
  if (argc < 2) {
    print_help(argv[0]);
    return 2;
  }

  std::string_view mode = argv[1];
  std::vector<const char*> filepaths;
  unsigned max_jobs = std::thread::hardware_concurrency();
  if (max_jobs == 0) max_jobs = 1;

  if (mode == "-h" || mode == "--help") {
    print_help(argv[0]);
    return 0;
  }

  if (mode == "--clear-cache") {
    std::string dir = cache_dir();
    if (!dir.empty()) {
      std::string path = dir + "/system_includes.cache";
      if (std::remove(path.c_str()) == 0)
        std::cerr << "Removed " << path << std::endl;
      else
        std::cerr << "No cache file at " << path << std::endl;
    } else {
      std::cerr << "Cannot determine cache directory" << std::endl;
    }
    return 0;
  }

  // Parse options and collect file arguments
  for (int i = 2; i < argc; i++) {
    std::string_view arg(argv[i]);
    if (arg == "-h" || arg == "--help") {
      print_help(argv[0]);
      return 0;
    } else if (arg == "--clear-cache") {
      std::string dir = cache_dir();
      if (!dir.empty()) std::remove((dir + "/system_includes.cache").c_str());
      std::cerr << "Cache cleared" << std::endl;
      continue;
    } else if (arg == "-I" && i + 1 < argc) {
      split_include_paths(argv[++i], g_user_include_paths);
    } else if (arg.size() > 2 && arg[0] == '-' && arg[1] == 'I') {
      split_include_paths(argv[i] + 2, g_user_include_paths);
    } else if (arg == "-j" || arg == "--jobs") {
      if (i + 1 < argc && argv[i+1][0] >= '0' && argv[i+1][0] <= '9') {
        max_jobs = static_cast<unsigned>(std::atoi(argv[++i]));
        if (max_jobs == 0) max_jobs = 1;
      }
    } else if (arg.size() > 2 && arg[0] == '-' && arg[1] == 'j' && arg[2] >= '0' && arg[2] <= '9') {
      max_jobs = static_cast<unsigned>(std::atoi(argv[i] + 2));
      if (max_jobs == 0) max_jobs = 1;
    } else if ((arg == "-x" || arg == "--extensions") && i + 1 < argc) {
      std::string_view exts(argv[++i]);
      size_t pos = 0;
      while (pos < exts.size()) {
        size_t sep = exts.find(',', pos);
        if (sep == std::string_view::npos) sep = exts.size();
        if (sep > pos) {
          std::string ext(exts.substr(pos, sep - pos));
          if (ext[0] != '.') ext = "." + ext;
          g_source_extensions.push_back(std::move(ext));
        }
        pos = sep + 1;
      }
    } else {
      filepaths.push_back(argv[i]);
    }
  }

  // Fall back to METASTATIC_CPP_INCLUDE_PATHS env var
  if (g_user_include_paths.empty()) {
    if (const char* env = std::getenv("METASTATIC_CPP_INCLUDE_PATHS"))
      split_include_paths(env, g_user_include_paths);
  }

  // Selftest mode
  if (mode == "selftest") {
    std::cout << do_selftest() << std::endl;
    return 0;
  }

  // Validate mode
  if (mode != "parse" && mode != "unparse" && mode != "fmt") {
    std::string escaped_mode;
    json_escape(escaped_mode, mode);
    std::cout << "{\"ok\":false,\"error\":{\"type\":\"UsageError\",\"msg\":\"Unknown mode: "
              << escaped_mode << "\"}}" << std::endl;
    return 2;
  }

  if (filepaths.empty()) {
    std::cout << "{\"ok\":false,\"error\":{\"type\":\"UsageError\",\"msg\":\"Missing input file path\"}}"
              << std::endl;
    return 0;
  }

  // Single file — fast path, no threading overhead
  if (filepaths.size() == 1) {
    std::cout << dispatch(mode, filepaths[0]) << std::endl;
    return 0;
  }

  // Multiple files — parallel processing with a work-stealing queue
  // Warm the system include path cache before spawning threads
  system_include_paths();

  std::mutex output_mutex;
  std::atomic<size_t> next_index{0};
  unsigned num_threads = std::min(max_jobs, static_cast<unsigned>(filepaths.size()));

  auto worker = [&] {
    while (true) {
      size_t idx = next_index.fetch_add(1, std::memory_order_relaxed);
      if (idx >= filepaths.size()) break;
      std::string result = dispatch(mode, filepaths[idx]);
      std::lock_guard<std::mutex> lock(output_mutex);
      std::cout << result << '\n';
    }
  };

  std::vector<std::thread> threads;
  threads.reserve(num_threads);
  for (unsigned t = 0; t < num_threads; t++)
    threads.emplace_back(worker);
  for (auto& t : threads) t.join();

  std::cout.flush();
  return 0;
}
