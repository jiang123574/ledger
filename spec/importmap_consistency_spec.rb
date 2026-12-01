# frozen_string_literal: true

require "rails_helper"

# importmap.rb 是逐个手动 pin 的（见文件内注释：Pin controllers manually / Propshaft compatibility）。
# 如果新增控制器只改了 controllers/index.js 而忘了加 pin，浏览器解析 import 时会失败，
# 导致整个 index.js 加载中断 —— 所有 Stimulus 控制器都失效（页面看起来"什么都点不动"）。
# CI 的 Assets 预编译和 RSpec 都发现不了，只有真实浏览器会暴露，因此用这条 spec 守住。
RSpec.describe "Importmap consistency" do
  it "pins every module imported by controllers/index.js" do
    index_source = Rails.root.join("app/javascript/controllers/index.js").read
    imported = index_source.scan(/from "(controllers\/[^"]+)"/).flatten.uniq

    importmap_source = Rails.root.join("config/importmap.rb").read
    pinned = importmap_source.scan(/^pin "([^"]+)"/).flatten

    missing = imported - pinned

    expect(missing).to be_empty, <<~MSG
      以下模块被 controllers/index.js import 但未在 config/importmap.rb 中 pin：
      #{missing.join("\n      ")}
      请在 config/importmap.rb 补上：pin "<module>", to: "<path>.js"
    MSG
  end
end
