// 教材用の決済画面スクリプト（PC用）。入力値は同じサイトの /api/pay にだけ送る。
(function () {
  "use strict";
  var form = document.getElementById("pay-form");
  var out = document.getElementById("pay-result");
  if (!form || !out) {
    return;
  }
  form.addEventListener("submit", function (ev) {
    ev.preventDefault();
    var data = { device: "pc" };
    ["card_name", "card_number", "exp", "cvc"].forEach(function (k) {
      data[k] = form.elements[k].value.trim();
    });
    data.amount = parseInt(form.elements.amount.value, 10);
    fetch("/api/pay", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(data)
    })
      .then(function (r) { return r.json(); })
      .then(function (j) {
        out.textContent = j.status === "approved"
          ? "お支払いを受け付けました（教材の模擬処理・PC画面）"
          : "お支払いできませんでした";
      })
      .catch(function () { out.textContent = "通信に失敗しました"; });
  });
})();
