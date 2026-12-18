import Testing

@testable import AppCore

/// Requests that ask to be shown how, which are guided before anything acts.
@Suite struct HowToRequestTests {
    @Test(arguments: [
        "How do I set a fixed IP address on my Mac?", "how to turn on dark mode", "Where is the Export button",
        "Where’s the Wi-Fi setting?", "teach me to make a pivot table", "Show me how to share this file",
        "怎么给 Mac 设置固定 IP", "如何打开深色模式", "导出按钮在哪里", "教我做数据透视表", "怎样把文件共享给同事",
    ])
    func howAndWhereQuestionsAreShown(_ text: String) {
        #expect(HowToRequest.matches(text))
    }

    @Test(arguments: [
        "Turn on dark mode", "Reply to Lin Yue", "How about lunch tomorrow, write it in Notes",
        "Set a fixed IP for me, how do I even start?", "Do it: how to fix the build", "打开深色模式",
        "帮我看看导出按钮在哪里然后点它", "这是怎么回事", "",
    ])
    func requestsToDoItAreNot(_ text: String) {
        #expect(!HowToRequest.matches(text))
    }
}
