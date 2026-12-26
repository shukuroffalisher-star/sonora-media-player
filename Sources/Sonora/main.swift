import AppKit

// связь могла оборваться, пока мы пишем в неё: это не повод закрываться
setvbuf(stdout, nil, _IOLBF, 0)
signal(SIGPIPE, SIG_IGN)
Words.start()
let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.run()
