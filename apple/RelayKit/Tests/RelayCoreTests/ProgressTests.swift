import Foundation
import Testing
@testable import RelayCore

@Suite struct ProgressTests {
    private func read(_ s: String...) -> RunProgress? { var r = ProgressReader(); for x in s { r.feed(x) }; return r.progress }
    private func near(_ a: Double?, _ b: Double) -> Bool { a.map { abs($0 - b) < 0.001 } ?? false }

    @Test func theUsualWaysOfSayingIt() {
        // tqdm redraws one line with no newline.
        var p = read("\r  0%|          | 0/100 [00:00<?, ?it/s]", "\r 45%|████▌     | 45/100 [00:10<00:12,  4.2it/s, loss=0.31]")
        #expect(near(p?.fraction, 0.45) && p?.metrics == [.init(name: "loss", value: "0.31")] && p?.label == "45 of 100", "\(String(describing: p))")
        // A plain script that sums up each epoch as it ends.
        p = read("Epoch 1/10 - loss: 0.90 - val_loss: 1.1 - acc: 45.2%\nEpoch 2/10 - loss: 0.70 - val_loss: 0.9 - acc: 61%\n")
        #expect(near(p?.fraction, 0.2) && p?.label == "Epoch 2 of 10" && p?.history == [0.9, 0.7] && p?.metrics.map(\.name) == ["loss", "val loss", "acc"] && p?.metrics.last?.value == "61%", "\(String(describing: p))")
        // Keras: a heading, then steps within it.
        p = read("Epoch 3/4\n", "\r 25/100 ━━━━━━━━━━━━━━━━━━━━ 3s 12ms/step - accuracy: 0.91 - loss: 0.28\r")
        #expect(near(p?.fraction, 2.25 / 4), "\(String(describing: p))")
        // PyTorch's own tutorials.
        p = read("Epoch [2/5], Step [300/600], Loss: 0.1234\n"); #expect(near(p?.fraction, 0.3) && p?.history == [0.1234])
        // Counted from 0, with a bar for the epochs themselves.
        p = read("Epoch 0/4 loss 2.0\n"); #expect(near(p?.fraction, 0.25))
        p = read("\rEpochs:  30%|███       | 3/10 [00:10<00:23,  3.3s/it]"); #expect(near(p?.fraction, 0.3) && p?.label == "Epoch 3 of 10")
        // Hugging Face prints a dictionary between redraws of its bar.
        p = read("\r 10%|█         | 50/500 [00:10<01:30]\n{'loss': 1.2, 'grad_norm': 0.8, 'learning_rate': 4.5e-05, 'epoch': 0.3}\n")
        #expect(near(p?.fraction, 0.1) && p?.metrics.map(\.value) == ["1.2", "0.8", "4.5e-05"], "\(String(describing: p))")
        #expect(near(read("[7/40] Compiling a.swift\n")?.fraction, 0.175) && near(read("[ 45%] Building CXX object\n")?.fraction, 0.45))
        #expect(near(read("tests/test_a.py ......   [ 62%]\n")?.fraction, 0.62) && near(read("######      40.5%\r")?.fraction, 0.405))
    }

    @Test func oneScriptWithSeveralParts() {
        var r = ProgressReader()
        r.feed("  Step 100: Pre-training loss = 0.9000\n"); #expect(r.progress?.fraction == nil && r.progress?.label == "Step 100" && r.progress?.metrics.first?.value == "0.9000")
        r.feed("Epoch 1/3: Average loss = 0.8\n  Step 200: Pre-training loss = 0.7\n"); #expect(near(r.progress?.fraction, 1 / 3) && r.progress?.label == "Epoch 1 of 3, step 200", "\(r.progress!)")
        r.feed("Epoch 3/3: Average loss = 0.5\n"); #expect(near(r.progress?.fraction, 1))
        r.feed("SFT Epoch 1/2: Average loss = 0.4\n"); #expect(near(r.progress?.fraction, 0.5) && r.progress?.label == "Epoch 1 of 2", "\(r.progress!)")
    }

    @Test func notEverythingIsProgress() {
        for s in ["Accuracy was 93% on the test set\n", "see docs/2024/12\n", "3/4 cup of sugar\n", "Listening on http://localhost:5173/\n", "2026-12-26 10:11:12 INFO ready\n", "100 files changed\n"] { #expect(read(s)?.fraction == nil, "\(s)") }
        #expect(read("floss 3\n") == nil)
    }

    @Test func aBrokenLossIsNoticed() {
        let p = read("step 5/10 loss 0.5\n", "step 6/10 loss nan\n")
        #expect(p?.metrics.first?.isBroken == true && p?.history == [0.5])
    }

    @Test func timeLeftAndCheckingAfterAnEpoch() {
        var r = ProgressReader(); let t = Date()
        r.feed("Epoch 1/2\n", now: t); r.feed("step 50/100 loss 1\n", now: t.addingTimeInterval(25))
        #expect(near(r.progress?.left, 75) && near(r.progress?.left(at: t.addingTimeInterval(45)), 55))
        r.feed("step 100/100 loss 1\n", now: t.addingTimeInterval(50)); r.feed("batch 1/10\n", now: t.addingTimeInterval(52))
        #expect(near(r.progress?.fraction, 0.5))
        // Something else starting afterwards begins its own estimate.
        var q = ProgressReader(); q.feed("Downloading 100%\n", now: t); q.feed("step 1/100\n", now: t.addingTimeInterval(10)); #expect(near(q.progress?.fraction, 0.01) && q.progress?.left == nil)
    }

    @Test func cutAnywhere() {
        let s = "\u{1b}[32mEpoch 1/3 loss 0.9\u{1b}[0m\r\nEpoch 2/3 loss 0.5\r\n"
        for i in 0...s.unicodeScalars.count { let k = s.unicodeScalars.index(s.startIndex, offsetBy: i); #expect(near(read(String(s.unicodeScalars[..<k]), String(s.unicodeScalars[k...]))?.fraction, 2 / 3)) }
        #expect(Terminal.clean("a\r\nb 1%\rb 2%\rb 3%\r\n\u{1b}[1mc\u{1b}[0m") == "a\nb 3%\nc")
    }

    @Test func longLogsStayQuickAndSmall() {
        var r = ProgressReader(); let t = ContinuousClock.now
        for i in 1...5000 { r.feed("step \(i)/5000 loss \(1 / Double(i)) lr 0.001\nsome other line of output that says nothing much\n") }
        #expect(r.progress!.history.count < 160 && near(r.progress?.fraction, 1)); print("@@", ContinuousClock.now - t)
    }

    @Test func aServerThatFinishedItsWorkIsJustRunning() {
        func job(_ line: String, background: Bool) -> Job? {
            var r = ProgressReader(); r.feed(line)
            var t = ToolCall(name: "shell", status: .running, summary: "cd /tmp/x && uv run python serve.py"); t.shell = "s"; t.inBackground = background; t.progress = r.progress
            return Conversation(id: "c", mode: .code, title: "", turns: [Turn(role: .assistant, author: "m", blocks: [Block(id: "b", kind: .tool, tool: t)])]).jobs.first
        }
        #expect(job("Epoch 2/2, loss: 6.3\n", background: true).map { $0.progress == nil } == true)
        #expect(near(job("Epoch 1/2, loss: 6.3\n", background: true)?.progress?.fraction, 0.5))
        #expect(near(job("Epoch 2/2, loss: 6.3\n", background: false)?.progress?.fraction, 1))
    }
    @Test func commandsAreShownWithoutTheirFolder() {
        #expect(ToolCall.brief("cd /Users/me/test && uv run python serve.py") == "uv run python serve.py")
        #expect(ToolCall.brief("cd \"/Users/me/my app\"; npm test") == "npm test" && ToolCall.brief("cd /tmp") == "cd /tmp" && ToolCall.brief("cdk deploy && ls") == "cdk deploy && ls")
    }
}
