import AppKit

enum MenuBarIcon {
    private static let templatePNG = """
    iVBORw0KGgoAAAANSUhEUgAAACQAAAAkCAYAAADhAJiYAAAAAXNSR0IArs4c6QAAAERlWElmTU0A
    KgAAAAgAAYdpAAQAAAABAAAAGgAAAAAAA6ABAAMAAAABAAEAAKACAAQAAAABAAAAJKADAAQAAAAB
    AAAAJAAAAAAqDuP8AAAD10lEQVRYCe2WWYiOURjH7fu+ZI2PCyX7hSVJQpQLVyghSxQjN4rkYly7
    MMlW5GJu3EiyJBeEKBQia5YLY8u+L2Osv5/mjDPv937TmO8zufCv33zv+5zznPOc5zznvNOgwX/V
    fwaa5DNlo3ycU3wbYhsCzVLaamVqXKtete9kdg5BSzgP36He1IKZelbis2oLZfAFFkFTqBd1Y5Yt
    cL+STfy2B+3P4Qe8g5nw1+W2GICTxizgvS8YyBM4DEXQFWqtutTQIEY3oOZgjRiUxWy2LkInMHvX
    YDzMBeuqHAouF+BkBvEtwsBWQDtYAqfA9pDBGTz/FQ1k1BcQAjIQeQi9wPYKsF17COogz3ndT/hn
    yROzE0IwThYmLa7s7Wk7GvWxXT7AOCiohjNaMjsGZ+30j2ZayLPHPg7YftvBLS+ITPdmiLcirH5D
    YgaP/m2wPQSl3wPIQEHkyXoMyYCeYhucMsN6bHFAoZZWpvT9Y5NpLgGDceB41daURz6pYRheQcii
    v/qfAy/QvGQxxrUTArqLfUCOkf1oWzPxIvT7CkuhzvKrXQrxVjmw79ZOTf8tTKD9IySzdBJbG6iT
    xuD1DMKgITvWk6euJrWmsRROwAUwOBfiFTAFUlXTZeW9sxi6gAOJsmb2w1VfIrXkuTN4yvSxVjxZ
    XgGfwE/JTGgF8+AYuIXVlFaQocM0HnaDEwW5RQ/BzDlZdxgFo8FbujcYiJP6rQv3jlnx2nDMCfAe
    psJpqKZcGbJ2isC0u10GLmWwEczCEjCwDJgZ68Ig0uQH1yy55cq+ZikrICdJ02SM+8DsmBUH2gtn
    wEyMBL9dHSFeVDnvHnfr7iW8hndwD8zKKugAzmumPcEuskrxYMFodpaD2bFuXNlWMO1zIANmRNl2
    A67AdbgLj8Cg/MhaP9bJatA3BOO4/rc5A6rd9GkBjaXTJNDJlewCB54PfUD7ZTgOZ+EmvKnEk2Qg
    YWt4/CWzkwG3X39l5mfDDjCLqTLAQ6CTzm6BKzP1rvQAuKoe0BbSFoQ5SyOwGJRjGmzAMWdBTk2k
    xW2IHdfyvgZcTVfIVbg05ZSBHwYXGoLx1/cjYJlkSSfvl6ST9WBNtYB8NBfnkPkQlAt3m4emDZyW
    Vh1M9cg0hz+0daH/HUgu2PfpYSwLK6g/D+FkBZtFvQ8uBUMevy/w3ZPwd34PzP2E/dfrMP5+hrAC
    f99Cajqx10U9cfK75tiBEp7Djc7jbxntOnCL7OzJWgZxFnnNS2a8HxTDNvAEe/lWyQ6xPEFmKgO3
    4DpUQCHlnJ4qF+qxd8uqlAzIhqZgCu0s//VPZeAnz/MrMUeX1hMAAAAASUVORK5CYII=
    """

    @MainActor
    static func image() -> NSImage {
        guard let data = Data(base64Encoded: templatePNG, options: .ignoreUnknownCharacters),
              let image = NSImage(data: data) else {
            preconditionFailure("AppKit could not load the built-in menu bar icon")
        }
        image.size = NSSize(width: 18, height: 18)
        image.isTemplate = true
        image.accessibilityDescription = "Annotate"
        return image
    }
}
