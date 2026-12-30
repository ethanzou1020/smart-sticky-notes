/*
 * SmartSticky deterministic evaluation layer.
 *
 * Runs inside JavaScriptCore. mathjs is loaded first as a global. All values
 * stay inside this JS world so units, matrices and arrays can be passed
 * between sticky-note lines without lossy Swift round-trips.
 */
(function (global) {
  'use strict';

  var math = global.math;
  if (!math) throw new Error('mathjs not loaded');

  function flatten(value, out) {
    if (Array.isArray(value)) {
      for (var i = 0; i < value.length; i++) flatten(value[i], out);
      return out;
    }
    if (value && typeof value.isMatrix === 'function' && value.isMatrix) {
      return flatten(value.toArray(), out);
    }
    if (value && typeof value.toArray === 'function') {
      return flatten(value.toArray(), out);
    }
    out.push(value);
    return out;
  }

  function finiteNumbers(args) {
    return flatten(args, []).filter(function (v) {
      return typeof v === 'number' && Number.isFinite(v);
    });
  }

  function originalAggregators() {
    return {
      sum: math.sum,
      mean: math.mean,
      min: math.min,
      max: math.max
    };
  }

  var original = originalAggregators();

  /*
   * Aggregators ignore invalid cells (NaN / text) instead of poisoning the
   * result. weightedAvg and sumIf explicitly pair rows so missing weights or
   * missing values are never silently replaced with zero.
   */
  function sum() {
    var vals = finiteNumbers(Array.prototype.slice.call(arguments));
    return vals.length ? original.sum(vals) : 0;
  }
  function mean() {
    var vals = finiteNumbers(Array.prototype.slice.call(arguments));
    if (!vals.length) throw new Error('没有可用数字，无法计算平均值');
    return original.mean(vals);
  }
  function min() {
    var vals = finiteNumbers(Array.prototype.slice.call(arguments));
    if (!vals.length) throw new Error('没有可用数字，无法计算最小值');
    return original.min(vals);
  }
  function max() {
    var vals = finiteNumbers(Array.prototype.slice.call(arguments));
    if (!vals.length) throw new Error('没有可用数字，无法计算最大值');
    return original.max(vals);
  }
  function count() {
    return finiteNumbers(Array.prototype.slice.call(arguments)).length;
  }

  function weightedAvg(values, weights) {
    var vs = flatten(values, []);
    var ws = flatten(weights, []);
    if (vs.length !== ws.length) throw new Error('两列长度不一致');
    var numerator = 0;
    var denominator = 0;
    for (var i = 0; i < vs.length; i++) {
      var v = vs[i];
      var w = ws[i];
      if (typeof v === 'number' && Number.isFinite(v) &&
          typeof w === 'number' && Number.isFinite(w)) {
        numerator += v * w;
        denominator += w;
      }
    }
    if (denominator === 0) throw new Error('权重合计为 0 或没有成对的有效数据');
    return numerator / denominator;
  }

  function sumIf(values, conditions, target) {
    var vs = flatten(values, []);
    var cs = flatten(conditions, []);
    if (vs.length !== cs.length) throw new Error('两列长度不一致');
    var total = 0;
    for (var i = 0; i < vs.length; i++) {
      if (cs[i] === target && typeof vs[i] === 'number' && Number.isFinite(vs[i])) {
        total += vs[i];
      }
    }
    return total;
  }

  function countIf(conditions, target) {
    var cs = flatten(conditions, []);
    var n = 0;
    for (var i = 0; i < cs.length; i++) {
      if (cs[i] === target) n++;
    }
    return n;
  }

  function parseDate(str) {
    if (typeof str !== 'string') throw new Error('日期需写成 "YYYY-MM-DD"');
    var m = /^(\d{4})-(\d{1,2})-(\d{1,2})$/.exec(str.trim());
    if (!m) throw new Error('日期需写成 "YYYY-MM-DD"');
    var y = Number(m[1]);
    var mo = Number(m[2]);
    var d = Number(m[3]);
    var t = Date.UTC(y, mo - 1, d);
    var dt = new Date(t);
    if (dt.getUTCFullYear() !== y || dt.getUTCMonth() !== mo - 1 || dt.getUTCDate() !== d) {
      throw new Error('无效日期：' + str);
    }
    return t;
  }

  function daysBetween(start, end) {
    return Math.round((parseDate(end) - parseDate(start)) / 86400000);
  }

  function dateAdd(date, days) {
    var t = parseDate(date) + Number(days) * 86400000;
    if (!Number.isFinite(t)) throw new Error('无法计算日期');
    var d = new Date(t);
    function pad(n) { return n < 10 ? '0' + n : '' + n; }
    return d.getUTCFullYear() + '-' + pad(d.getUTCMonth() + 1) + '-' + pad(d.getUTCDate());
  }

  function today() {
    var d = new Date();
    function pad(n) { return n < 10 ? '0' + n : '' + n; }
    return d.getFullYear() + '-' + pad(d.getMonth() + 1) + '-' + pad(d.getDate());
  }

  math.import({
    sum: sum,
    mean: mean,
    min: min,
    max: max,
    count: count,
    weightedAvg: weightedAvg,
    sumIf: sumIf,
    countIf: countIf,
    daysBetween: daysBetween,
    dateAdd: dateAdd,
    today: today
  }, { override: true });

  function UserError(message) {
    this.name = 'StickyUserError';
    this.message = message;
  }
  UserError.prototype = Object.create(Error.prototype);
  UserError.prototype.constructor = UserError;

  function friendlyError(error) {
    if (!error) return '计算失败';
    if (error instanceof UserError) return error.message;
    var message = String(error.message || error);
    var symbol = /Undefined symbol ([^\s]+)/.exec(message);
    if (symbol) {
      return '未知名称 ' + symbol[1] + '：列请写 @列名，引用便签数值请用 $1';
    }
    var fn = /Undefined function ([^\s]+)/.exec(message);
    if (fn) return '不支持函数 ' + fn[1];
    if (/Unexpected end of expression/.test(message) || /end of expression/.test(message)) {
      return '公式不完整';
    }
    if (/Syntax error/.test(message)) return '公式有误：' + message;
    if (/Unexpected type of argument/.test(message) || /TypeError/.test(message)) {
      return '公式类型不匹配：' + message;
    }
    if (/Dimension mismatch|DimensionError/.test(message)) return '数组长度不匹配';
    if (/Units do not match/.test(message)) return '单位不匹配';
    if (/Cannot convert/.test(message)) return '类型无法转换：' + message;
    if (/Division by zero/.test(message)) return '不能除以零';
    return '计算失败：' + message;
  }

  function normalizeColumns(columns) {
    return (columns || []).map(function (c, index) {
      var values = (c.values || []).map(function (v) {
        if (v === null || v === undefined || v === '') return NaN;
        return v;
      });
      return { name: String(c.name), key: '__st_col_' + index, values: values };
    });
  }

  function isIdentStart(ch) {
    return /[A-Za-z_\u4e00-\u9fff]/.test(ch);
  }
  function isIdentPart(ch) {
    return /[A-Za-z0-9_\u4e00-\u9fff]/.test(ch);
  }

  function preprocess(expression, columns, noteID, line) {
    var columnByName = {};
    for (var c = 0; c < columns.length; c++) columnByName[columns[c].name] = columns[c].key;
    var out = '';
    var usedRefs = {};
    var i = 0;
    while (i < expression.length) {
      var ch = expression[i];
      if (ch === '"' || ch === "'") {
        var quote = ch;
        out += ch;
        i++;
        while (i < expression.length) {
          var qch = expression[i];
          out += qch;
          if (qch === '\\' && i + 1 < expression.length) {
            out += expression[i + 1];
            i += 2;
            continue;
          }
          i++;
          if (qch === quote) break;
        }
        continue;
      }
      if (ch === '@') {
        var name = null;
        if (expression[i + 1] === '[') {
          var close = expression.indexOf(']', i + 2);
          if (close === -1) throw new UserError('列引用缺少右括号 ]');
          name = expression.slice(i + 2, close);
          i = close + 1;
        } else {
          var start = i + 1;
          var end = start;
          if (start >= expression.length || !isIdentStart(expression[start])) {
            throw new UserError('@ 后面需要列名，例如 @样本量 或 @[列 名]');
          }
          while (end < expression.length && isIdentPart(expression[end])) end++;
          name = expression.slice(start, end);
          i = end;
        }
        var key = columnByName[name];
        if (!key) {
          if (noteID && columns.length === 0) {
            throw new UserError('这张便签没有表格列，不能使用 @' + name);
          }
          throw new UserError('未知列：@' + name);
        }
        out += key;
        continue;
      }
      if (ch === '$') {
        var digitStart = i + 1;
        var digitEnd = digitStart;
        while (digitEnd < expression.length && /[0-9]/.test(expression[digitEnd])) digitEnd++;
        if (digitEnd === digitStart) throw new UserError('引用变量需写成 $1、$2 这样的形式');
        var n = Number(expression.slice(digitStart, digitEnd));
        if (!Number.isInteger(n) || n < 1 || n > line.refs.length) {
          throw new UserError('引用变量 $' + n + ' 不存在');
        }
        usedRefs[n] = true;
        out += '__st_ref_' + n;
        i = digitEnd;
        continue;
      }
      out += ch;
      i++;
    }
    return { expression: out, usedRefs: usedRefs };
  }

  function displayResult(value) {
    if (value === undefined || value === null) return null;
    if (typeof value === 'string') return value;
    if (typeof value === 'number') {
      if (!Number.isFinite(value)) return null;
      return math.format(value, { precision: 14 });
    }
    try {
      return math.format(value, { precision: 12 });
    } catch (e) {
      return String(value);
    }
  }

  function evaluateGraph(payloadJson) {
    var payload = typeof payloadJson === 'string' ? JSON.parse(payloadJson) : payloadJson;
    var notes = payload.notes || [];
    var noteByID = {};
    var lineByID = {};
    var columnsByNote = {};
    var results = {};
    var values = {};
    var errors = {};
    var state = {}; // 0 unvisited, 1 visiting, 2 finished

    for (var n = 0; n < notes.length; n++) {
      var note = notes[n];
      noteByID[note.id] = note;
      columnsByNote[note.id] = normalizeColumns(note.columns || []);
      for (var l = 0; l < (note.lines || []).length; l++) {
        var line = note.lines[l];
        lineByID[line.id] = { noteID: note.id, line: line };
      }
    }

    function evalLine(lineID) {
      if (state[lineID] === 2) {
        if (errors[lineID] !== undefined) throw new UserError(errors[lineID]);
        return values[lineID];
      }
      if (state[lineID] === 1) throw new UserError('循环引用');
      state[lineID] = 1;
      var entry = lineByID[lineID];
      try {
        if (!entry) throw new UserError('引用的来源行已删除');
        var noteID = entry.noteID;
        var line = entry.line;
        var columns = columnsByNote[noteID] || [];
        var expression = String(line.expression || '');
        if (expression.trim() === '') {
          state[lineID] = 2;
          values[lineID] = undefined;
          results[lineID] = { display: '', error: null, kind: 'empty' };
          return undefined;
        }
        var prepared = preprocess(expression, columns, noteID, line);
        var processed = prepared.expression;
        var scope = {};
        for (var c = 0; c < columns.length; c++) scope[columns[c].key] = columns[c].values;
        var refs = line.refs || [];
        for (var r = 0; r < refs.length; r++) {
          // A reference the user has edited out of the formula is dormant. It
          // must not break the line if its source disappears.
          if (!prepared.usedRefs[r + 1]) continue;
          var ref = refs[r];
          var sourceNote = ref && noteByID[ref.noteID];
          var sourceLine = ref && lineByID[ref.lineID];
          if (!ref || !sourceNote || !sourceLine || sourceLine.noteID !== ref.noteID) {
            throw new UserError('引用失效：来源便签或来源行已删除');
          }
          var refValue;
          try {
            refValue = evalLine(ref.lineID);
          } catch (inner) {
            if (inner instanceof UserError && inner.message === '循环引用') throw inner;
            throw new UserError('引用的来源有误：' + friendlyError(inner));
          }
          if (refValue === undefined) throw new UserError('引用的来源没有结果');
          scope['__st_ref_' + (r + 1)] = refValue;
        }
        var value;
        try {
          value = math.evaluate(processed, scope);
        } catch (mathError) {
          throw new UserError(friendlyError(mathError));
        }
        var display = displayResult(value);
        if (display === null) {
          if (typeof value === 'number' && !Number.isFinite(value)) {
            throw new UserError('结果不是有效数字');
          }
          throw new UserError('没有结果');
        }
        values[lineID] = value;
        state[lineID] = 2;
        results[lineID] = {
          display: display,
          error: null,
          kind: math.typeOf(value)
        };
        return value;
      } catch (e) {
        var message = friendlyError(e);
        errors[lineID] = message;
        state[lineID] = 2;
        results[lineID] = { display: '', error: message, kind: 'error' };
        throw new UserError(message);
      }
    }

    Object.keys(lineByID).forEach(function (lineID) {
      try {
        evalLine(lineID);
      } catch (e) {
        // Each line's error is recorded in results; keep evaluating others.
      }
    });

    return JSON.stringify({ results: results });
  }

  global.__smartSticky = {
    evaluateGraph: evaluateGraph,
    version: (math.version || 'unknown')
  };
})(globalThis);
