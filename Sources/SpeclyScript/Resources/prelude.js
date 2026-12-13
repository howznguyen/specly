// Sandboxed Postman-compatible `pm.*` and idiomatic `specly.*` runtime prelude.
// Runs inside QuickJS-NG with Chai loaded on `globalThis.chai`.
// The host moves JSON in via `__begin(inputJSON)` and out via `__end()`.
(function (g) {
  "use strict";
  var state = null;

  function stringifyVar(v) {
    if (v === null || v === undefined) return "";
    return typeof v === "string" ? v : String(v);
  }

  function formatArg(a) {
    if (typeof a === "string") return a;
    if (a === undefined) return "undefined";
    if (a === null) return "null";
    if (a instanceof Error) return a.message ? a.name + ": " + a.message : String(a);
    if (typeof a === "object") {
      try { return JSON.stringify(a); } catch (_) { return String(a); }
    }
    return String(a);
  }

  function parseHeaderInput(arg1, arg2) {
    if (arg1 && typeof arg1 === "object") {
      var k = arg1.key !== undefined ? arg1.key : arg1.name;
      if (k === undefined || k === null) return null;
      return { key: String(k), value: arg1.value === undefined || arg1.value === null ? "" : String(arg1.value) };
    }
    if (typeof arg1 === "string") {
      if (arg2 !== undefined) {
        return { key: arg1, value: arg2 === null ? "" : String(arg2) };
      }
      var idx = arg1.indexOf(":");
      if (idx !== -1) {
        return { key: arg1.slice(0, idx).trim(), value: arg1.slice(idx + 1).trim() };
      }
      return { key: arg1, value: "" };
    }
    return null;
  }

  function makeScope(storeKey, wireScope) {
    return {
      get: function (k) {
        var key = String(k);
        var map = state.vars[storeKey];
        return Object.prototype.hasOwnProperty.call(map, key) ? map[key] : undefined;
      },
      set: function (k, v) {
        var key = String(k);
        var val = stringifyVar(v);
        state.vars[storeKey][key] = val;
        state.changes.push({ scope: wireScope, key: key, value: val });
      },
      unset: function (k) {
        var key = String(k);
        delete state.vars[storeKey][key];
        state.changes.push({ scope: wireScope, key: key, value: null });
      },
      has: function (k) {
        return Object.prototype.hasOwnProperty.call(state.vars[storeKey], String(k));
      },
      toObject: function () {
        return Object.assign({}, state.vars[storeKey]);
      },
      replaceIn: function (s) {
        return String(s).replace(/\{\{([^}]+)\}\}/g, function (m, k) {
          var key = k.trim();
          var map = state.vars[storeKey];
          return Object.prototype.hasOwnProperty.call(map, key) ? String(map[key]) : m;
        });
      }
    };
  }

  function makeReadOnlyHeaders(initialList) {
    var list = (initialList || []).map(function (h) {
      return { key: String(h.name !== undefined ? h.name : h.key), value: String(h.value || "") };
    });
    return {
      get: function (name) {
        var n = String(name).toLowerCase();
        for (var i = 0; i < list.length; i++) {
          if (list[i].key.toLowerCase() === n) return list[i].value;
        }
        return undefined;
      },
      has: function (name) {
        return this.get(name) !== undefined;
      },
      toObject: function () {
        var o = {};
        for (var i = 0; i < list.length; i++) o[list[i].key] = list[i].value;
        return o;
      },
      all: function () {
        return list.map(function (e) { return { key: e.key, value: e.value }; });
      },
      each: function (fn) {
        if (typeof fn !== "function") return;
        for (var i = 0; i < list.length; i++) fn({ key: list[i].key, value: list[i].value });
      }
    };
  }

  function makeRequestHeaders(initialList, mutable) {
    var list = (initialList || []).map(function (h) {
      return { key: String(h.name !== undefined ? h.name : h.key), value: String(h.value || "") };
    });

    function removeFromArray(arr, lowerName) {
      for (var i = arr.length - 1; i >= 0; i--) {
        if (arr[i].name.toLowerCase() === lowerName) arr.splice(i, 1);
      }
    }

    function removeStringFromArray(arr, lowerName) {
      for (var i = arr.length - 1; i >= 0; i--) {
        if (arr[i].toLowerCase() === lowerName) arr.splice(i, 1);
      }
    }

    return {
      get: function (name) {
        var n = String(name).toLowerCase();
        for (var i = 0; i < list.length; i++) {
          if (list[i].key.toLowerCase() === n) return list[i].value;
        }
        return undefined;
      },
      has: function (name) {
        return this.get(name) !== undefined;
      },
      add: function (arg1, arg2) {
        if (!mutable) return;
        var parsed = parseHeaderInput(arg1, arg2);
        if (!parsed || !parsed.key) return;
        var lower = parsed.key.toLowerCase();
        var existed = false;
        for (var i = 0; i < list.length; i++) {
          if (list[i].key.toLowerCase() === lower) { existed = true; break; }
        }
        list.push({ key: parsed.key, value: parsed.value });
        removeStringFromArray(state.mutations.headerRemovals, lower);
        if (existed) {
          state.mutations.headerAdds.push({ name: parsed.key, value: parsed.value });
        } else {
          state.mutations.headerUpserts.push({ name: parsed.key, value: parsed.value });
        }
      },
      upsert: function (arg1, arg2) {
        if (!mutable) return;
        var parsed = parseHeaderInput(arg1, arg2);
        if (!parsed || !parsed.key) return;
        var lower = parsed.key.toLowerCase();
        var replaced = false;
        for (var i = 0; i < list.length; i++) {
          if (list[i].key.toLowerCase() === lower) {
            list[i] = { key: parsed.key, value: parsed.value };
            replaced = true;
            // Remove any additional duplicate entries in the live list.
            for (var j = list.length - 1; j > i; j--) {
              if (list[j].key.toLowerCase() === lower) list.splice(j, 1);
            }
            break;
          }
        }
        if (!replaced) list.push({ key: parsed.key, value: parsed.value });
        removeStringFromArray(state.mutations.headerRemovals, lower);
        removeFromArray(state.mutations.headerAdds, lower);
        var updatedUpsert = false;
        for (var k = 0; k < state.mutations.headerUpserts.length; k++) {
          if (state.mutations.headerUpserts[k].name.toLowerCase() === lower) {
            state.mutations.headerUpserts[k] = { name: parsed.key, value: parsed.value };
            updatedUpsert = true;
            break;
          }
        }
        if (!updatedUpsert) {
          state.mutations.headerUpserts.push({ name: parsed.key, value: parsed.value });
        }
      },
      remove: function (name) {
        if (!mutable) return;
        var key = String(name);
        var lower = key.toLowerCase();
        for (var i = list.length - 1; i >= 0; i--) {
          if (list[i].key.toLowerCase() === lower) list.splice(i, 1);
        }
        removeFromArray(state.mutations.headerUpserts, lower);
        removeFromArray(state.mutations.headerAdds, lower);
        var already = false;
        for (var j = 0; j < state.mutations.headerRemovals.length; j++) {
          if (state.mutations.headerRemovals[j].toLowerCase() === lower) { already = true; break; }
        }
        if (!already) state.mutations.headerRemovals.push(key);
      },
      toObject: function () {
        var o = {};
        for (var i = 0; i < list.length; i++) o[list[i].key] = list[i].value;
        return o;
      },
      all: function () {
        return list.map(function (e) { return { key: e.key, value: e.value }; });
      },
      each: function (fn) {
        if (typeof fn !== "function") return;
        for (var i = 0; i < list.length; i++) fn({ key: list[i].key, value: list[i].value });
      }
    };
  }

  g.__begin = function (input) {
    var inp = typeof input === "string" ? JSON.parse(input) : input;
    var isPrerequest = inp.phase === "prerequest";
    state = {
      vars: {
        environment: Object.assign({}, inp.environment || {}),
        collection: Object.assign({}, inp.collectionVariables || {}),
        local: Object.assign({}, inp.localVariables || {})
      },
      changes: [],
      mutations: {
        headerUpserts: [],
        headerAdds: [],
        headerRemovals: [],
        urlOverride: null,
        methodOverride: null,
        bodyOverride: null
      },
      tests: [],
      logs: []
    };

    var expect = g.chai.expect;

    // Request object (mutable in prerequest, read-only in test).
    var reqIn = inp.request || {};
    var reqUrl = reqIn.url == null ? "" : String(reqIn.url);
    var reqMethod = reqIn.method == null ? "GET" : String(reqIn.method);
    var reqBody = reqIn.body == null ? "" : String(reqIn.body);
    var reqHeaders = makeRequestHeaders(reqIn.headers || [], isPrerequest);

    var request = { headers: reqHeaders };
    Object.defineProperty(request, "url", {
      enumerable: true,
      get: function () { return reqUrl; },
      set: function (v) {
        if (!isPrerequest) return;
        reqUrl = v == null ? "" : String(v);
        state.mutations.urlOverride = reqUrl;
      }
    });
    Object.defineProperty(request, "method", {
      enumerable: true,
      get: function () { return reqMethod; },
      set: function (v) {
        if (!isPrerequest) return;
        reqMethod = v == null ? "" : String(v).toUpperCase();
        state.mutations.methodOverride = reqMethod;
      }
    });
    Object.defineProperty(request, "body", {
      enumerable: true,
      get: function () { return reqBody; },
      set: function (v) {
        if (!isPrerequest) return;
        if (v === null || v === undefined) {
          reqBody = "";
        } else if (typeof v === "string") {
          reqBody = v;
        } else if (typeof v === "object" && typeof v.raw === "string") {
          reqBody = v.raw;
        } else {
          reqBody = JSON.stringify(v);
        }
        state.mutations.bodyOverride = reqBody;
      }
    });

    // Response object (populated in test phase).
    var resIn = inp.response || null;
    var response = undefined;
    if (resIn) {
      var bodyText = resIn.body == null ? "" : String(resIn.body);
      var resHeaders = makeReadOnlyHeaders(resIn.headers || []);
      response = {
        code: resIn.status,
        status: resIn.statusText || "",
        responseTime: resIn.responseTimeMs || 0,
        headers: resHeaders,
        text: function () { return bodyText; },
        json: function () { return JSON.parse(bodyText); }
      };
      response.to = {
        have: {
          status: function (code) {
            if (typeof code === "number") expect(resIn.status, "response status code").to.equal(code);
            else expect(response.status, "response status").to.equal(code);
          },
          header: function (k, v) {
            expect(resHeaders.has(k), "response header " + k).to.equal(true);
            if (v !== undefined) expect(resHeaders.get(k), "response header " + k).to.equal(v);
          },
          jsonBody: function (path) {
            var j = response.json();
            if (path) expect(j).to.have.nested.property(path);
          }
        },
        be: {}
      };
      Object.defineProperty(response.to.be, "ok", {
        get: function () { expect(resIn.status, "response status code").to.be.within(200, 299); }
      });
      Object.defineProperty(response.to.be, "json", {
        get: function () {
          try { JSON.parse(bodyText); } catch (e) { throw new Error("expected response body to be valid JSON: " + e.message); }
        }
      });
    }

    var envScope = makeScope("environment", "environment");
    var colScope = makeScope("collection", "collection");
    var varOrder = ["local", "environment", "collection"];

    var pm = {
      environment: envScope,
      collectionVariables: colScope,
      globals: envScope,
      variables: {
        get: function (k) {
          var key = String(k);
          for (var i = 0; i < varOrder.length; i++) {
            var map = state.vars[varOrder[i]];
            if (Object.prototype.hasOwnProperty.call(map, key)) return map[key];
          }
          return undefined;
        },
        set: function (k, v) {
          var key = String(k);
          var val = stringifyVar(v);
          state.vars.local[key] = val;
          state.changes.push({ scope: "local", key: key, value: val });
        },
        unset: function (k) {
          var key = String(k);
          delete state.vars.local[key];
          state.changes.push({ scope: "local", key: key, value: null });
        },
        has: function (k) {
          var key = String(k);
          for (var i = 0; i < varOrder.length; i++) {
            if (Object.prototype.hasOwnProperty.call(state.vars[varOrder[i]], key)) return true;
          }
          return false;
        },
        toObject: function () {
          return Object.assign({}, state.vars.collection, state.vars.environment, state.vars.local);
        },
        replaceIn: function (s) {
          var self = this;
          return String(s).replace(/\{\{([^}]+)\}\}/g, function (m, k) {
            var v = self.get(k.trim());
            return v === undefined ? m : String(v);
          });
        }
      },
      request: request,
      response: response,
      expect: expect,
      test: function (name, fn) {
        var t0 = Date.now();
        try {
          fn();
          state.tests.push({ name: String(name), passed: true, error: null, durationMs: Date.now() - t0 });
        } catch (e) {
          var msg = (e && e.message) ? String(e.message) : String(e);
          state.tests.push({ name: String(name), passed: false, error: msg, durationMs: Date.now() - t0 });
        }
      }
    };

    g.pm = pm;
    g.specly = pm;

    function logWith(level) {
      return function () {
        var parts = [];
        for (var i = 0; i < arguments.length; i++) parts.push(formatArg(arguments[i]));
        state.logs.push({ level: level, message: parts.join(" ") });
      };
    }

    g.console = {
      log: logWith("log"),
      info: logWith("info"),
      warn: logWith("warn"),
      error: logWith("error")
    };

    return "ok";
  };

  g.__end = function () {
    if (!state) return JSON.stringify({ tests: [], variableChanges: [], requestMutations: { headerUpserts: [], headerAdds: [], headerRemovals: [] }, logs: [] });
    var out = JSON.stringify({
      tests: state.tests,
      variableChanges: state.changes,
      requestMutations: state.mutations,
      logs: state.logs
    });
    state = null;
    return out;
  };
})(globalThis);
